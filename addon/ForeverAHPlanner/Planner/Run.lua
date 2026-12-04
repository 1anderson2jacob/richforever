-- A plan being followed: its steps with progress, saved per character so /reload and
-- relogs keep your place. Steps run in plan order; a step is ready when the steps it
-- depends on are done. Pure Lua 5.1 (no WoW API).

local _, ns = ...
ns = ns or {}

local Run = {}
ns.Run = Run

local COPY = { "type", "where", "key", "itemId", "qty", "price", "minPrice", "value", "avgBuy", "hours", "start",
    "risk", "spellId", "perCraft", "makes", "cooldown", "reagents", "items", "reagent" }

--- Start following `plan` (from Plans.BuildAll). Only plain data is kept, for SavedVariables.
function Run.New(plan, now)
    local steps = {}
    for i, s in ipairs(plan.steps) do
        local step = { index = i, status = "todo", done = 0, depends = {} }
        for _, k in ipairs(COPY) do
            step[k] = s[k]
        end
        step.plannedQty = s.qty
        for j, d in ipairs(s.depends or {}) do
            step.depends[j] = d
        end
        steps[i] = step
    end
    return { kind = plan.kind, title = plan.title, startedAt = now, steps = steps }
end

local function ready(run, step)
    if step.status ~= "todo" then
        return false
    end
    for _, d in ipairs(step.depends) do
        if run.steps[d].status ~= "done" then
            return false
        end
    end
    return true
end

--- The step to do now, or nil when the plan is finished: the first ready step in plan order.
--- Plan order batches all buys at an AH before its posts on purpose: on Forever purchases
--- arrive by mail, so posting each item right after buying it would cost a mailbox trip each.
--- A focused step (Run.Focus) comes first until it is finished, even one still waiting for
--- others: you chose it (you may have its items another way).
function Run.Current(run)
    local focus = run.focus and run.steps[run.focus]
    if focus and focus.status == "todo" then
        return focus
    end
    run.focus = nil
    for _, step in ipairs(run.steps) do
        if ready(run, step) then
            return step
        end
    end
    return nil
end

local AH_STEP = { buy = true, post = true }

--- The ready AH step (buy or post) for `itemId` at house `where` ("own"/"neutral"; nil matches
--- any), or nil. At most one exists per item and house: a post waits for its buy.
function Run.ReadyFor(run, itemId, where)
    for _, step in ipairs(run.steps) do
        if AH_STEP[step.type] and step.itemId == itemId and (where == nil or step.where == where)
            and ready(run, step) then
            return step
        end
    end
    return nil
end

--- The first unfinished step for `itemId`, ready or not, or nil.
function Run.NextFor(run, itemId)
    for _, step in ipairs(run.steps) do
        if step.itemId == itemId and step.status == "todo" then
            return step
        end
    end
    return nil
end

--- The first step `step` still waits for, or nil when it is ready.
function Run.Blocker(run, step)
    for _, d in ipairs(step.depends) do
        if run.steps[d].status ~= "done" then
            return run.steps[d]
        end
    end
    return nil
end

--- Work on `step` now, out of plan order (you opened its item in the AH window, cast its
--- recipe, or chose it), even if steps it depends on aren't done. Plan order resumes when it is
--- finished.
function Run.Focus(run, step)
    run.focus = step.index
end

local function dependents(run, step)
    local list = {}
    for _, s in ipairs(run.steps) do
        for _, d in ipairs(s.depends) do
            if d == step.index then
                list[#list + 1] = s
            end
        end
    end
    return list
end

--- Skip a step and everything that depends on it (posting what you never bought).
function Run.Skip(run, step)
    if step.status ~= "todo" then
        return
    end
    step.status = "skipped"
    for _, s in ipairs(dependents(run, step)) do
        Run.Skip(run, s)
    end
end

local MAKES = { buy = true, vendorbuy = true, craft = true } -- steps whose units later steps use

--- Finish a step. A buy or craft that got fewer units than planned caps the steps that sell
--- them (a craft makes perCraft units per cast); with none, those steps are skipped. `manual`
--- (the Done button) trusts you: a step with nothing tracked counts as fully done.
function Run.Complete(run, step, manual)
    if step.status ~= "todo" then
        return
    end
    step.status = "done"
    if MAKES[step.type] then
        local got = step.done
        if got <= 0 and manual then
            got = step.qty
        end
        if got <= 0 then
            for _, s in ipairs(dependents(run, step)) do
                Run.Skip(run, s)
            end
            return
        end
        local units = step.type == "craft" and math.floor(got * (step.perCraft or 1)) or got
        for _, s in ipairs(dependents(run, step)) do
            if s.type == "post" or s.type == "vendor" then
                s.qty = math.min(s.qty, units)
            elseif s.type == "craft" and got < step.qty then
                -- A reagent bought short: the crafts using it, in plan order, get what was bought
                -- and cast only what their reagents cover; one left with none is skipped.
                for _, r in ipairs(s.reagents or {}) do
                    if r.itemId == step.itemId and (r.bought or 0) > 0 then
                        local share = math.min(r.bought, units)
                        units = units - share
                        local per = r.need / math.max(1, s.plannedQty or s.qty)
                        local casts = math.floor((r.need - r.bought + share) / per + 1e-9)
                        if casts < 1 then
                            Run.Skip(run, s)
                        else
                            s.qty = math.min(s.qty, casts)
                        end
                    end
                end
            end
        end
    end
end

--- Record how many units of the step are done; finishes it when the target is reached.
--- Returns true when the step finished.
function Run.Progress(run, step, done)
    step.done = math.max(0, math.floor(done))
    if step.status == "todo" and step.qty > 0 and step.done >= step.qty then
        Run.Complete(run, step)
        return true
    end
    return false
end

--- A live check found only `reachable` units at or below the buy price (counting what you
--- already bought): lower the target to that, or back up toward the plan when more appear.
--- Returns true when this finished the step.
function Run.Retarget(run, step, reachable)
    if step.status ~= "todo" or reachable < 1 then
        return false
    end
    step.qty = math.min(step.plannedQty, math.floor(reachable))
    return Run.Progress(run, step, step.done)
end

--- Replace the followed plan with `plan`, rebuilt from current gold and data, keeping what you
--- hold. A buy you started counts as bought (its sell steps shrink to what you got). Sell
--- steps (post, vendor) for items already bought carry over: those at your faction house and
--- vendor sales go first, Blackwater posts right after the new plan's trip there (a trip is
--- added when the new plan has none). Finished steps are dropped. Returns the new run and how
--- many steps carried over.
function Run.Replan(old, plan, now)
    for _, s in ipairs(old.steps) do
        if s.type == "buy" and s.status == "todo" and s.done > 0 then
            Run.Complete(old, s)
        end
    end
    local home, away = {}, {}
    for _, s in ipairs(old.steps) do
        if (s.type == "post" or s.type == "vendor") and s.status == "todo" and not Run.Blocker(old, s) then
            local c = {}
            for k, v in pairs(s) do
                c[k] = v
            end
            c.depends, c.carried = {}, true -- its buy belongs to the old plan
            if s.type == "post" and s.where == "neutral" then
                away[#away + 1] = c
            else
                home[#home + 1] = c
            end
        end
    end
    local new = Run.New(plan, now)
    local steps = {}
    local first = 1
    -- Up to and including the trip to your faction's AH (collecting from the bank or mailbox
    -- may come first), then sell what you hold there.
    for i, s in ipairs(new.steps) do
        if s.start then
            for j = 1, i do
                steps[j] = new.steps[j]
            end
            first = i + 1
            break
        end
    end
    for _, c in ipairs(home) do
        steps[#steps + 1] = c
    end
    local placed = #away == 0
    for i = first, #new.steps do
        local s = new.steps[i]
        steps[#steps + 1] = s
        if not placed and s.type == "travel" and s.where == "neutral" then
            for _, c in ipairs(away) do
                steps[#steps + 1] = c
            end
            placed = true
        end
    end
    if not placed then
        steps[#steps + 1] = { type = "travel", where = "neutral", status = "todo", done = 0, depends = {} }
        for _, c in ipairs(away) do
            steps[#steps + 1] = c
        end
    end
    -- Renumber: the new plan's depends name its own step numbers; map them to the final ones.
    local final = {}
    for i, s in ipairs(steps) do
        final[s] = i
    end
    for _, s in ipairs(new.steps) do
        for j, d in ipairs(s.depends) do
            s.depends[j] = final[new.steps[d]]
        end
    end
    for i, s in ipairs(steps) do
        s.index = i
    end
    new.steps = steps
    return new, #home + #away
end

Run.MORE_GOLD = { share = 0.2, min = 10000 } -- "more gold than when it was made": +20% and +1g

--- Why a replan would help now, or nil: a newer data file (`dataAt`, its generatedAt) than the
--- plan was built from, a skipped buy whose gold is unused, or clearly more `gold` than at the
--- start (sales, gold made elsewhere; less gold is expected, buys spend it). Runs remember
--- dataAt and goldAt from when they were made (UI/StepPanel.lua sets them).
function Run.ReplanReason(run, dataAt, gold)
    if run.dataAt and dataAt and dataAt > run.dataAt then
        return "new market data since this plan was made"
    end
    for _, s in ipairs(run.steps) do
        if s.type == "buy" and s.status == "skipped" then
            return "a skipped buy left its gold unused"
        end
    end
    if run.goldAt and gold and gold > run.goldAt * (1 + Run.MORE_GOLD.share)
        and gold - run.goldAt >= Run.MORE_GOLD.min then
        return "you have more gold than when it was made"
    end
    return nil
end

--- Finished (done or skipped) and total step counts.
function Run.Counts(run)
    local finished = 0
    for _, s in ipairs(run.steps) do
        if s.status ~= "todo" then
            finished = finished + 1
        end
    end
    return finished, #run.steps
end

return Run
