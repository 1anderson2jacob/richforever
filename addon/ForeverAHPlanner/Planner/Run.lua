-- A plan being followed: its steps with progress, saved per character so /reload and
-- relogs keep your place. Steps run in plan order; a step is ready when the steps it
-- depends on are done. Pure Lua 5.1 (no WoW API).

local _, ns = ...
ns = ns or {}

local Run = {}
ns.Run = Run

local COPY = { "type", "where", "key", "itemId", "qty", "price", "minPrice", "value", "avgBuy", "hours", "start",
    "back", "place", "minutes", "estimated", "placeId", "npc", "detour",
    "risk", "spellId", "perCraft", "makes", "cooldown", "reagents", "items", "reagent", "recurring", "readyAt",
    "teaches", "level", "perDay", "payback", "skillLine", "from", "to", "segments", "tier", "how", "costKnown", "rank",
    "castNo", "casts", "later",
    -- Recipe sources (11 Dec 2026): a named NPC, an untimed trip, list prices, stock, a held recipe.
    "named", "unknown", "listed", "limited", "held", "zone", "bought" }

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

--- Units a recurring craft step has made so far.
local function made(step)
    return math.floor((step.done or 0) * (step.perCraft or 1))
end

--- Seconds until `step` may start (a craft waiting for its recipe's cooldown), or nil when it
--- isn't waiting on the clock. Without `now`, time is ignored.
function Run.WaitLeft(step, now)
    if step.status == "todo" and step.readyAt and now and step.readyAt > now then
        return step.readyAt - now
    end
    return nil
end

--- Whether dependency `d` still holds `step` back. A sale fed by a recurring craft opens as
--- each cast makes units: it waits only while everything made so far is sold.
local function holds(d, step)
    if d.status == "done" then
        return false
    end
    if d.recurring and d.status == "todo" and (step.type == "post" or step.type == "vendor") then
        return made(d) <= (step.done or 0)
    end
    return true
end

local function ready(run, step, now)
    if step.status ~= "todo" or Run.WaitLeft(step, now) then
        return false
    end
    for _, d in ipairs(step.depends) do
        if holds(run.steps[d], step) then
            return false
        end
    end
    return true
end

--- The step to do now, or nil when nothing is (the plan is finished, or what's left waits for
--- a cooldown: Run.NextWait). The plan's order already batches by place, and at each AH puts
--- all buys before the posts of what they buy on purpose: on Forever purchases arrive by mail,
--- so posting each item right after buying it would cost a mailbox trip each. On top of it,
--- clocks start first: a ready cooldown cast goes before anything else (a cooldown left
--- unused is time lost). A focused step (Run.Focus) comes first until it is finished, even
--- one still waiting for others: you chose it (you may have its items another way). `now`
--- (unix seconds) holds back crafts waiting for their cooldown; without it time is ignored.
function Run.Current(run, now)
    local focus = run.focus and run.steps[run.focus]
    if focus and focus.status == "todo" and not Run.WaitLeft(focus, now) then
        return focus
    end
    run.focus = nil -- finished, or a recurring craft now waiting for its cooldown
    local first
    for _, step in ipairs(run.steps) do
        if ready(run, step, now) then
            if step.type == "craft" and step.cooldown then
                return step
            end
            first = first or step
        end
    end
    return first
end

--- Of the unfinished steps waiting on the clock, the one whose cooldown ends first, and the
--- seconds left; nil when none waits.
function Run.NextWait(run, now)
    local best, left
    for _, step in ipairs(run.steps) do
        local w = Run.WaitLeft(step, now)
        if w and (not left or w < left) then
            best, left = step, w
        end
    end
    return best, left
end

--- The unfinished steps after `first` (the step shown as current), in the order you'd reach
--- them if each were finished in turn: Run.Current's rules, so a ready cooldown cast jumps ahead,
--- and a craft waiting for its cooldown comes once nothing else can be done. At most `limit`
--- steps (nil: all).
function Run.Upcoming(run, now, first, limit)
    local list, gone = {}, {}
    if first then
        gone[first.index] = true
    end
    local function open(step)
        if step.status ~= "todo" or gone[step.index] then
            return false
        end
        for _, d in ipairs(step.depends) do
            if not gone[d] and holds(run.steps[d], step) then
                return false
            end
        end
        return true
    end
    while #list < (limit or math.huge) do
        local pick, cast, waiting, left
        for _, step in ipairs(run.steps) do
            if open(step) then
                local w = Run.WaitLeft(step, now)
                if w then
                    if not left or w < left then
                        waiting, left = step, w
                    end
                elseif step.type == "craft" and step.cooldown then
                    cast = step
                    break
                else
                    pick = pick or step
                end
            end
        end
        local step = cast or pick or waiting
        if not step then
            break
        end
        gone[step.index] = true
        list[#list + 1] = step
    end
    return list
end

--- Copy what the character's cooldowns say (`cooldowns`: { [spellId] = readyAt }, 0 = ready;
--- Holdings) onto the run's unfinished cooldown crafts: casting another recipe of the category
--- pushes them back. Only ever later: a cast counted by the step panel (Run.Cast) may come
--- before Detect has recorded it.
function Run.SyncCooldowns(run, cooldowns)
    for _, step in ipairs(run.steps) do
        local at = step.type == "craft" and step.cooldown and step.status == "todo" and cooldowns
            and cooldowns[step.spellId]
        if at and at > (step.readyAt or 0) then
            step.readyAt = at
        end
    end
end

--- A cast of `step` (a craft with a cooldown) was counted at `now`: the next one waits for it,
--- whether that's the same step (a recurring craft, from plans made before 7 Dec 2026) or the
--- plan's next cast step of the recipe (a step per cast), whose planned time gives way to the real one.
function Run.Cast(step, now, run)
    if not step.cooldown then
        return
    end
    if step.recurring and step.status == "todo" then
        step.readyAt = now + step.cooldown
    elseif step.castNo and run then
        for _, s in ipairs(run.steps) do
            if s.type == "craft" and s.spellId == step.spellId and s.status == "todo" and s.castNo
                and s.castNo > step.castNo then
                s.readyAt = now + step.cooldown
                break
            end
        end
    end
end

--- Units sell step `step` can sell in all: its quantity, or what its recurring craft has made
--- so far when that craft isn't finished.
function Run.Sellable(run, step)
    local qty = step.qty
    for _, d in ipairs(step.depends or {}) do
        local dep = run.steps[d]
        if dep and dep.recurring and dep.status == "todo" then
            qty = math.min(qty, made(dep))
        end
    end
    return qty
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

--- The first step `step` still waits for, or nil when none holds it back (it may still wait
--- for a cooldown: Run.WaitLeft).
function Run.Blocker(run, step)
    for _, d in ipairs(step.depends) do
        if holds(run.steps[d], step) then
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

local complete -- Run.Complete without the undo record (the two call each other)

local function skip(run, step)
    if step.status ~= "todo" then
        return
    end
    if step.recurring and (step.done or 0) > 0 then
        -- The casts left are skipped; what was made is still sold.
        complete(run, step)
        return
    end
    step.status = "skipped"
    for _, s in ipairs(dependents(run, step)) do
        skip(run, s)
    end
end

local function snapshot(run)
    local list = {}
    for i, s in ipairs(run.steps) do
        list[i] = { status = s.status, qty = s.qty, done = s.done }
    end
    return list
end

--- After `fn` finished `step`, record on it what changed in the run (its own status, the
--- steps it skipped, the sales it capped), before and after, for Run.Undo. Plain data, saved.
local function recorded(run, step, fn)
    if step.status ~= "todo" then
        return -- already finished: keep its record
    end
    local before = snapshot(run)
    fn()
    if step.status == "todo" then
        return
    end
    local changes = {}
    for i, s in ipairs(run.steps) do
        local b = before[i]
        if b and (b.status ~= s.status or b.qty ~= s.qty or b.done ~= s.done) then
            changes[#changes + 1] = { index = i, before = b, after = { status = s.status, qty = s.qty, done = s.done } }
        end
    end
    step.undo = changes
    run.finishes = (run.finishes or 0) + 1
    step.finishNo = run.finishes -- the order steps were finished in, for Run.LastFinished
end

--- The step finished last (done or skipped, not the ones its skip took along), or nil.
function Run.LastFinished(run)
    local last
    for _, s in ipairs(run.steps) do
        if s.status ~= "todo" and s.finishNo and (not last or s.finishNo > last.finishNo) then
            last = s
        end
    end
    return last
end

--- Skip a step and everything that depends on it (posting what you never bought).
function Run.Skip(run, step)
    recorded(run, step, function()
        skip(run, step)
    end)
end

local MAKES = { buy = true, vendorbuy = true, craft = true } -- steps whose units later steps use

complete = function(run, step, manual)
    if step.status ~= "todo" then
        return
    end
    -- Done on the sale of a recurring craft's output between casts: what's made so far is
    -- sold; the step stays open for the next casts.
    local sellable = (step.type == "post" or step.type == "vendor") and Run.Sellable(run, step)
    if manual and sellable and sellable < step.qty then
        step.done = math.max(step.done or 0, sellable)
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
                skip(run, s)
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
                            skip(run, s)
                        else
                            s.qty = math.min(s.qty, casts)
                        end
                    end
                end
            end
        end
    end
end

--- Finish a step. A buy or craft that got fewer units than planned caps the steps that sell
--- them (a craft makes perCraft units per cast); with none, those steps are skipped. `manual`
--- (the Done button) trusts you: a step with nothing tracked counts as fully done.
function Run.Complete(run, step, manual)
    recorded(run, step, function()
        complete(run, step, manual)
    end)
end

--- Reopen a step marked done or skipped by mistake, putting back what that changed: the steps
--- it skipped and the sale quantities it capped, each only while it is still as it was left
--- (a capped post since finished stays finished; units since posted keep counting). A count
--- that had reached the target starts over, or the next count would finish it again. A step
--- finished without a record (before 17 Dec 2026) reopens alone. Returns true when it reopened.
function Run.Undo(run, step)
    if step.status == "todo" then
        return false
    end
    for _, c in ipairs(step.undo or {}) do
        local s = run.steps[c.index]
        if s and s.status == c.after.status then
            s.status = c.before.status
            if s.qty == c.after.qty then
                s.qty = c.before.qty
            end
            if s.done == c.after.done then
                s.done = c.before.done
            end
            s.undo = nil
        end
    end
    step.status, step.undo, step.finishNo = "todo", nil, nil
    if (step.qty or 0) > 0 and (step.done or 0) >= step.qty then
        step.done = 0
    end
    return true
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

--- Whether `step` is a sale the next plan must keep: an unfinished post or vendor sale, ready,
--- of units the plan bought or crafted (or carried over from the plan before). Sales of what you
--- already held aren't: a new plan plans those again from what you hold, with the settings tab's
--- bags and bank switches (the user, 8 Dec 2026: with bags off, Replan still posted from them).
function Run.Carries(run, step)
    if not ((step.type == "post" or step.type == "vendor") and step.status == "todo") or Run.Blocker(run, step)
        or Run.Sellable(run, step) <= step.done then
        return false
    end
    if step.carried then
        return true
    end
    for _, d in ipairs(step.depends or {}) do
        local dep = run.steps[d]
        if dep and (dep.type == "buy" or dep.type == "craft") then
            return true
        end
    end
    return false
end

--- Replace the followed plan with `plan`, rebuilt from current gold and data, keeping what you
--- hold. A buy you started counts as bought (its sell steps shrink to what you got). Sell
--- steps (post, vendor) for items already bought carry over: each house's posts right after
--- the new plan's first trip there and its collect steps (a trip is added at the end when it
--- has none), vendor sales after its first trip. Finished steps are dropped. Returns the new run and how
--- many steps carried over.
function Run.Replan(old, plan, now)
    for _, s in ipairs(old.steps) do
        -- A recurring craft between casts counts as what it made so far; the new plan casts
        -- again (from what you hold) when the cooldown allows.
        if (s.type == "buy" or (s.type == "craft" and s.recurring)) and s.status == "todo" and s.done > 0 then
            Run.Complete(old, s)
        end
    end
    -- Carried sales by where they happen: posts at each house, and vendor sales (anywhere).
    local carried = { own = {}, neutral = {}, vendor = {} }
    for _, s in ipairs(old.steps) do
        if Run.Carries(old, s) then
            local c = {}
            for k, v in pairs(s) do
                c[k] = v
            end
            c.qty = Run.Sellable(old, s)
            c.depends, c.carried = {}, true -- its buy belongs to the old plan
            local list = s.type == "vendor" and carried.vendor or (s.where == "neutral" and carried.neutral)
                or carried.own
            list[#list + 1] = c
        end
    end
    local new = Run.New(plan, now)
    local steps = {}
    local function put(list)
        for _, c in ipairs(list) do
            steps[#steps + 1] = c
        end
    end
    -- Each house's carried posts go right after the new plan's first trip there, vendor sales
    -- after its first trip (any stop has a vendor nearby); before any step when it has no trip.
    -- A house the new plan doesn't visit gets a trip at the end.
    local placed = { own = #carried.own == 0, neutral = #carried.neutral == 0, vendor = #carried.vendor == 0 }
    local trips = false
    for _, s in ipairs(new.steps) do
        trips = trips or s.type == "travel"
    end
    if not trips then
        put(carried.own)
        put(carried.vendor)
        placed.vendor, placed.own = true, true
    end
    -- Placed once a trip's collect steps are behind it (they come right after the first trip).
    local arrived
    local function flush()
        if not arrived then
            return
        end
        if (arrived == "own" or arrived == "neutral") and not placed[arrived] then
            put(carried[arrived])
            placed[arrived] = true
        end
        if not placed.vendor then
            put(carried.vendor)
            placed.vendor = true
        end
        arrived = nil
    end
    for _, s in ipairs(new.steps) do
        if s.type ~= "collect" then
            flush()
        end
        steps[#steps + 1] = s
        if s.type == "travel" then
            arrived = s.where
        end
    end
    flush()
    for _, side in ipairs({ "own", "neutral" }) do
        if not placed[side] then
            steps[#steps + 1] = { type = "travel", where = side, status = "todo", done = 0, depends = {} }
            put(carried[side])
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
    return new, #carried.own + #carried.neutral + #carried.vendor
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
