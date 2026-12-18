-- The four plans (docs/spec.md, "How each plan chooses"): each is a greedy knapsack over the
-- candidate actions under the plan's own score and limits, then laid out as ordered steps.
-- Pure Lua 5.1 (no WoW API).

local _, ns = ...
ns = ns or {}

local Plans = {}
ns.Plans = Plans

-- The low-risk and gold-per-hour plans were removed 6 Dec 2026 (the user's choice): Quickest and
-- Deadline each take a highest risk instead (Plans.WithinRisk).
Plans.ORDER = { "quickest", "most", "invest", "level" }
Plans.TITLES = {
    quickest = "Quickest gold",
    most = "Most gold by deadline",
    invest = "Investments",
    level = "Leveling",
}
-- The plans with a risk cap, and the caps in order. Each step (action) must be at or below the
-- cap: its level from Plans.ActionRisk; vendor sales ("none") always qualify, and while sale data
-- is still learning (every level "learning") the cap can't apply.
Plans.RISK_CAPPED = { quickest = true, most = true }
Plans.RISK_LEVELS = { "low", "medium", "high" }
local RISK_RANK = { none = 0, low = 1, medium = 2, high = 3 }
-- The Investments plan (2d part 2): recipes to buy on your AH and learn, valued by a week of
-- crafting with them, those that pay back within env.paybackDays, quickest payback first.
Plans.INVEST_DAYS = 7
Plans.INVEST_MAX = 10

-- No plan is cut at a number of actions (the user, 7 Dec 2026: a 20-action cap left Quickest
-- short of its goal). Quickest stops at its goal, Deadline when your play time over its window
-- is used. This only guards against a broken data file making a plan of thousands of steps.
Plans.MAX_ACTIONS = 200
-- Default round trip to a Blackwater AH (about 8 min from Stormwind to Booty Bay and back, per the user),
-- env.travelMinutes (the settings tab). Used for a trip Shortest Path Forever can't estimate (not
-- installed, or the AH not recorded yet; Planner/Travel.lua).
Plans.TRAVEL_MINUTES = 8
Plans.QUICKEST_WINDOWS = { 1, 2, 3, 5, 7 } -- days tried, shortest first
-- The quickest plan scores profit per day until the gold is in hand (c.goldDays: the last cast,
-- the sale, an hour in the mail for AH gold), counting every action as at least this long: an
-- 8 h auction, the shortest post the planner makes (Market.SHORT_POST_HOURS; the user, 3 Dec
-- 2026). Counted as 0 days, a vendor sale's score dwarfed far bigger AH sales of the same item
-- (3 Dec 2026: Gold Bars from Iron to Gold went to a vendor for 33s instead of the AH for 71s
-- after risk).
Plans.QUICKEST_MIN_DAYS = 8 / 24

local function adjusted(c)
    return c.profit - c.risk
end

--- Whether action `c` may go into a plan whose highest risk is `cap` ("low", "medium", "high";
--- nil = no cap): its level (Plans.ActionRisk, the plan window's risk column) at or below the
--- cap, nothing else. Low once also asked for the old low-risk plan's steady-seller filter; that
--- dropped rows the column called low, so it was removed (the user, 6 Dec 2026). Vendor sales
--- always qualify; while every level is "learning" nothing is held back.
function Plans.WithinRisk(c, env, cap)
    if not cap or cap == "high" or c.sink == "vendor" then
        return true
    end
    local level = Plans.ActionRisk(c, env).level
    if level == "learning" then
        return true
    end
    return (RISK_RANK[level] or 3) <= (RISK_RANK[cap] or 3)
end

--- An action's play time today: all of it but cooldown casts on later days.
function Plans.TodayMinutes(c)
    return c.minutes - (c.laterMinutes or 0)
end

--- A candidate evaluated again against what is still free (`state`), at most `maxQty` units
--- (casts for a craft); nil when it no longer pays.
local function reevaluate(ctx, c, maxQty, state)
    local Candidates = ns.Candidates
    if c.kind == "craft" and c.learn then
        return Candidates.EvaluateLearn(ctx, c.learn, c.sink, maxQty, state, true)
    elseif c.kind == "craft" then
        return Candidates.EvaluateCraft(ctx, c.spellId, c.sink, maxQty, state)
    elseif c.kind == "held" then
        return Candidates.EvaluateHeld(ctx, c.key, c.sink, maxQty, state.pool)
    end
    return Candidates.Evaluate(ctx, c.key, c.src, c.sink, maxQty)
end

--- Greedy knapsack: take candidates in score order while they fit. A candidate that doesn't
--- fit the remaining capital is shrunk to what does. One action per item and source house
--- (they would buy the same listings) and per item and sink house (they would compete for the
--- same buyers). Held sales and crafts share what you hold and are evaluated again against
--- what earlier picks left (`state`): held units, and AH units already bought (a craft buying a
--- reagent another craft or a flip also buys pays the next listings up). A flip of an item a
--- craft buys as a reagent is left out, and so is a second cast in a cooldown category. The one
--- exception to one sale per item and sink: selling what you hold and crafting more of it may
--- share an item and sink, whichever comes first, the second only up to what that market takes
--- (Market.SellCap) (the user, 7 Dec 2026: an Arcanite Bar in the bags was left out because the
--- transmute's sale took the slot).
local function pick(ctx, cands, score, limits)
    -- Held items a craft could use are sold as they are only after the crafts have taken what
    -- they need (a craft takes held reagents only when that beats selling them).
    local reagents = {}
    for _, c in ipairs(cands) do
        for _, g in ipairs(c.reagents or {}) do
            reagents[g.key] = true
        end
    end
    local order = {}
    for i, c in ipairs(cands) do
        order[i] = { c = c, s = score(c), late = c.kind == "held" and reagents[c.key] == true }
    end
    table.sort(order, function(a, b)
        if a.late ~= b.late then
            return b.late
        elseif a.s ~= b.s then
            return a.s > b.s
        end
        if a.c.key ~= b.c.key then
            return a.c.key < b.c.key
        end
        return (a.c.spellId or 0) < (b.c.spellId or 0)
    end)

    local state = { pool = {}, taken = {} }
    for key, p in pairs(ctx.pool) do
        state.pool[key] = { all = p.all, sell = p.sell }
    end
    local cooldowns = {}
    -- days: the slowest sale (risk, "slow sellers"); goldDays: when all the gold is in hand;
    -- minutes: all your play time, todayMinutes: today's (not cooldown casts on later days).
    -- On a route (limits.route, Travel.Route), its travel counts from the start, and only
    -- actions that fit its order are taken.
    local route = limits.route
    local travel = route and route.minutes or 0
    -- Trips to vendors and trainers away from the route (limits.detours, Travel.Detours) are
    -- counted as an action needing one is taken, once per place (`detours`, `detourMinutes`).
    local plan = { actions = {}, profit = 0, risk = 0, capital = 0, minutes = travel, todayMinutes = travel,
        days = 0, goldDays = 0, neutral = false, detours = {}, detourMinutes = 0 }
    local function onRoute(c)
        return not route or ns.Travel.Fits(route.sides, c)
    end
    local buys, sells = {}, {}
    for _, entry in ipairs(order) do
        ns.Market.Pause()
        if #plan.actions >= (limits.maxActions or Plans.MAX_ACTIONS) then
            break
        end
        if limits.target and plan.profit - plan.risk >= limits.target then
            break
        end
        local c = entry.c
        local buyKey, sellKey = c.key .. "@" .. c.src, c.key .. ">" .. c.sink
        local cd = c.cdCategory and c.cdCategory ~= 0 and ("cat" .. c.cdCategory) or (c.cooldown and ("spell" .. c.spellId))
        -- Never buy more of an item you hold to sell (sell yours instead), nor flip a reagent.
        local holding = (c.src == "own" or c.src == "neutral") and c.sink ~= "vendor" and ctx.pool[c.key]
            and ctx.pool[c.key].sell > 0
        local sold = sells[sellKey]
        local shares = c.kind == "held" or c.kind == "craft"
        local joining = sold and c.sink ~= "vendor" and shares and not sold.kinds[c.kind] and not sold.kinds.flip
        if not buys[buyKey] and (c.sink == "vendor" or not sold or joining) and not (cd and cooldowns[cd])
            and not (c.src == "own" and state.taken[c.key]) and not holding and onRoute(c) then
            local maxQty
            if joining then
                -- What that market still takes: units for a held sale, casts for a craft.
                local dst = ns.Market.View(ctx.fields, ctx.houses[c.sink], c.key)
                local room = dst and ns.Market.SellCap(dst, ctx.days, ctx.capScale) - sold.units or 0
                maxQty = c.kind == "craft" and math.floor(room / math.max(1, c.perCraft or 1)) or room
            end
            if maxQty and maxQty < 1 then
                c = nil -- the other sale already takes what that market can
            elseif c.kind == "craft" or c.kind == "held" then
                c = reevaluate(ctx, c, maxQty, state)
            end
            local room = (limits.capital or math.huge) - plan.capital
            if c and c.capital > room and room > 0 then
                local per = c.capital / (c.crafts or c.qty)
                c = reevaluate(ctx, c, math.floor(room / per), state)
            end
            local extra, fresh = 0, nil
            if c and limits.detours then
                for key, minutes in pairs(limits.detours(c) or {}) do
                    if not plan.detours[key] then
                        extra = extra + minutes
                        fresh = fresh or {}
                        fresh[key] = true
                    end
                end
            end
            -- A craft evaluated again may buy reagents it didn't (held ones taken by an earlier
            -- pick): check its route again.
            if c and c.capital <= room and (not limits.allow or limits.allow(c)) and onRoute(c)
                and plan.todayMinutes + Plans.TodayMinutes(c) + extra <= (limits.minutes or math.huge) then
                plan.actions[#plan.actions + 1] = c
                plan.profit = plan.profit + c.profit
                plan.risk = plan.risk + c.risk
                plan.capital = plan.capital + c.capital
                plan.minutes = plan.minutes + c.minutes + extra
                plan.todayMinutes = plan.todayMinutes + Plans.TodayMinutes(c) + extra
                plan.detourMinutes = plan.detourMinutes + extra
                for key in pairs(fresh or {}) do
                    plan.detours[key] = true
                end
                plan.days = math.max(plan.days, c.days)
                plan.goldDays = math.max(plan.goldDays, c.goldDays)
                plan.neutral = plan.neutral or c.neutral
                buys[buyKey] = true
                if c.sink ~= "vendor" then
                    sold = sold or { units = 0, kinds = {} }
                    sold.units = sold.units + c.qty
                    sold.kinds[shares and c.kind or "flip"] = true
                    sells[sellKey] = sold
                end
                if cd then
                    cooldowns[cd] = true
                end
                for key, units in pairs(c.uses or {}) do
                    local p = state.pool[key]
                    p.all = p.all - units
                    p.sell = math.max(0, math.min(p.sell - (c.kind == "held" and units or 0), p.all))
                end
                for key, units in pairs(c.takes or {}) do
                    state.taken[key] = (state.taken[key] or 0) + units
                    buys[key .. "@own"] = true -- no flip of a reagent being bought
                end
                if c.src == "own" then
                    state.taken[c.key] = (state.taken[c.key] or 0) + c.qty
                end
            end
        end
    end
    return plan
end

--- Collect steps for held units a plan uses (`need`: { [key] = units }) that aren't in your bags
--- (`held`, Holdings.Merge, says where: bags first, then the mailbox, then the bank): one per
--- place, bank then mailbox. Returns { [key] = { collect step indices } }.
local function addCollects(add, need, held)
    local keys = {}
    for k in pairs(need) do
        keys[#keys + 1] = k
    end
    table.sort(keys)
    local fetch = { bank = {}, mail = {} }
    for _, key in ipairs(keys) do
        local e = held and held[key] or {}
        local left = need[key] - (e.bags or 0)
        local fromMail = math.max(0, math.min(left, e.mail or 0))
        if fromMail > 0 then
            fetch.mail[#fetch.mail + 1] = { key = key, itemId = ns.Market.ItemId(key), qty = fromMail }
        end
        left = left - fromMail
        if left > 0 then
            fetch.bank[#fetch.bank + 1] = { key = key, itemId = ns.Market.ItemId(key), qty = left }
        end
    end
    local collectFor = {}
    for _, place in ipairs({ "bank", "mail" }) do
        local items = fetch[place]
        if #items > 0 then
            local total = 0
            for _, it in ipairs(items) do
                total = total + it.qty
            end
            local index = add({ type = "collect", where = place, items = items, qty = total, gold = 0 })
            for _, it in ipairs(items) do
                collectFor[it.key] = collectFor[it.key] or {}
                table.insert(collectFor[it.key], index)
            end
        end
    end
    return collectFor
end

--- Steps in the order you'd walk them: collect what the plan uses from your bank and mailbox;
--- then at each stop of the plan's route (plan.route, Travel.Route) post what you bring first
--- (its sell clock starts), then buy everything (flips and reagents), post what sells there and
--- vendor what goes to a vendor; buy vendor reagents; craft; post and vendor what you crafted.
--- Today's usual route is your faction's AH, then Blackwater, then back. `held` (Holdings.Merge) says
--- where held units are: bags first, then the mailbox, then the bank. A craft with a cooldown
--- that isn't ready yet waits for it (`readyAt`, from `now`); one cast more than once is a step
--- per cast (`castNo` of `casts`), each with its own post.
local function layoutSteps(plan, held, now, sessionMinutes)
    local steps = {}
    local function add(step)
        steps[#steps + 1] = step
        step.index = #steps
        return step.index
    end
    local function each(filter, fn)
        for _, c in ipairs(plan.actions) do
            if filter(c) then
                fn(c)
            end
        end
    end
    -- Held units the plan uses that aren't in your bags: one Collect step per place.
    local need = {}
    each(function(c) return c.uses ~= nil end, function(c)
        for key, units in pairs(c.uses) do
            need[key] = (need[key] or 0) + units
        end
    end)
    local collectFor = {} -- key -> collect step indices
    -- Collect steps come first: you stop at the bank on the way to the first AH (the user, 7 Dec
    -- 2026: "Go to the AH", then "Get items from your bank" read backwards). Travel.PlaceSteps
    -- names the bank on the way.
    local function collect()
        collectFor = addCollects(add, need, held)
    end
    local function heldDepends(c)
        local deps, seen = {}, {}
        for key in pairs(c.uses or {}) do
            for _, d in ipairs(collectFor[key] or {}) do
                if not seen[d] then
                    seen[d] = true
                    deps[#deps + 1] = d
                end
            end
        end
        table.sort(deps)
        return deps
    end

    local buyStep, craftStep = {}, {}
    -- Casts that wait for a cooldown (a later cast of a recipe cast several times, or a first
    -- cast not ready yet) go in a final section, `later`, in time order, each followed by its
    -- post; the plan window puts a "Later" heading over it (the user, 7 Dec 2026: casts days
    -- away listed in sequence read as steps done in that order). A ready cast goes with the
    -- other crafts.
    local laterCasts, castCount, firstLater = {}, {}, {}
    --- The post after cast `k` of craft `c` (castCount[c] of them): its share of the units, gold and risk.
    local function castPost(c, k, later)
        local n = castCount[c] or 1
        local per = math.floor(c.qty / n)
        local units = k < n and per or c.qty - per * (n - 1)
        local share = units / c.qty
        local risk = c.riskInfo and { level = c.riskInfo.level, why = c.riskInfo.why,
            amount = math.floor((c.riskInfo.amount or 0) * share) }
        add({ type = "post", where = c.sink, action = c, key = c.key, itemId = c.itemId, qty = units,
            price = c.sellPrice, minPrice = c.minSell, value = c.value, hours = c.postHours,
            gold = math.floor((c.profit + c.cost) * share), depends = { craftStep[c][k] }, risk = risk,
            later = later })
    end
    local function buy(c)
        buyStep[c] = add({ type = "buy", where = c.src, action = c, key = c.key, itemId = c.itemId, qty = c.qty,
            price = c.maxBuy, avgBuy = c.avgBuy, gold = -c.cost, risk = c.riskInfo })
    end
    local function sell(c)
        local depends
        if c.kind == "craft" and firstLater[c] then
            return -- its post comes with the cast, in the later section
        elseif c.kind == "craft" and castCount[c] then
            castPost(c, 1) -- the later casts' posts come with them, at the end (laterCasts)
            return
        elseif c.kind == "craft" then
            depends = { craftStep[c][1] }
        elseif c.kind == "held" then
            depends = heldDepends(c)
        else
            depends = { buyStep[c] }
        end
        if c.sink == "vendor" then
            add({ type = "vendor", where = c.src, action = c, key = c.key, itemId = c.itemId, qty = c.qty,
                price = c.vendorSell, gold = c.revenue, depends = depends, risk = c.riskInfo })
        else
            add({ type = "post", where = c.sink, action = c, key = c.key, itemId = c.itemId, qty = c.qty,
                price = c.sellPrice, minPrice = c.minSell, value = c.value, hours = c.postHours,
                gold = c.profit + c.cost, depends = depends, risk = c.riskInfo })
        end
    end
    local function isCraft(c)
        return c.kind == "craft"
    end
    local function isHeld(c)
        return c.kind == "held"
    end
    -- The plan's route (Travel.Route on the shape its actions fit): a trip step per stop, the
    -- first `start`, then what's done there. Each action's stops (Travel.Assign): where it buys,
    -- where it sells, and where a craft is cast (where its reagents are bought, else where it
    -- sells, else the first stop). Without stops (nothing needs an AH) the steps go in one block.
    local route = plan.route or { sides = {}, stops = {} }
    local buyAt, sellAt, castAt = {}, {}, {}
    for _, c in ipairs(plan.actions) do
        local b, s = ns.Travel.Assign(route.sides, c)
        if b == false then -- not on this route (can't happen: the route was chosen to fit)
            b, s = nil, nil
        end
        buyAt[c], sellAt[c] = b, s
        castAt[c] = b or s or 1
    end
    local recipeBuy, learnStep, vendorStep, reagentStep = {}, {}, {}, {}
    --- Reagents of the crafts cast at stop `v`: AH ones merged into one buy per item at the
    --- strictest max price; vendor ones (vials and the like) one step per item.
    local function reagentsAt(v)
        local merged, order, vendorItems, vendorOrder = {}, {}, {}, {}
        each(function(c) return isCraft(c) and castAt[c] == v end, function(c)
            for _, g in ipairs(c.reagents) do
                if g.ah > 0 then
                    local m = merged[g.key]
                    if not m then
                        m = { key = g.key, itemId = g.itemId, qty = 0, cost = 0, maxBuy = g.maxBuy }
                        merged[g.key] = m
                        order[#order + 1] = m
                    end
                    m.qty, m.cost = m.qty + g.ah, m.cost + g.ahCost
                    m.maxBuy = math.min(m.maxBuy, g.maxBuy)
                    -- A reagent's risk is its craft's (the riskiest one, when several use it).
                    if c.riskInfo and (not m.risk or (c.riskInfo.amount or 0) > (m.risk.amount or 0)) then
                        m.risk = c.riskInfo
                    end
                end
                if g.vendor > 0 then
                    local vi = vendorItems[g.key]
                    if not vi then
                        vi = { key = g.key, itemId = g.itemId, qty = 0, price = g.vendorBuy }
                        vendorItems[g.key] = vi
                        vendorOrder[#vendorOrder + 1] = vi
                    end
                    vi.qty = vi.qty + g.vendor
                    if c.riskInfo and (not vi.risk or (c.riskInfo.amount or 0) > (vi.risk.amount or 0)) then
                        vi.risk = c.riskInfo
                    end
                end
            end
        end)
        return order, vendorOrder
    end
    --- Craft step(s) for `c`, after its reagent buys, vendor buys, collect steps and learning.
    local function craft(c)
        local deps = heldDepends(c)
        local reagents = {}
        for _, g in ipairs(c.reagents) do
            reagents[#reagents + 1] = { itemId = g.itemId, need = g.need, bought = g.ah + g.vendor }
            if reagentStep[g.key] then
                deps[#deps + 1] = reagentStep[g.key]
            end
            if vendorStep[g.key] then
                deps[#deps + 1] = vendorStep[g.key]
            end
        end
        if learnStep[c] then
            deps[#deps + 1] = learnStep[c]
        end
        -- A recipe with a cooldown cast several times in the window is a step per cast (the user,
        -- 7 Dec 2026: "Craft 3 x Arcanite Bar" read as a batch, and only one cast fits each
        -- cooldown): cast k waits for cast k - 1 and, as planned, until Candidates.CastAt has it
        -- (each time it's ready for a cooldown of a day or more; for a shorter one, within your
        -- session a day: the user, 7 Dec 2026, Iron to Gold's 6 casts in 3 days showed as hourly,
        -- five hours of waiting); the cast itself sets when the next is ready (Run.Cast).
        local casts = (c.cooldown and c.crafts > 1) and c.crafts or 1
        castCount[c] = casts > 1 and casts or nil
        craftStep[c] = {}
        for k = 1, casts do
            local castReagents = reagents
            if casts > 1 then
                castReagents = {}
                for _, g in ipairs(reagents) do
                    castReagents[#castReagents + 1] = { itemId = g.itemId, need = math.ceil(g.need / casts),
                        bought = math.ceil(g.bought / casts) }
                end
            end
            local wait = c.cooldown and ns.Candidates.CastAt(c.cooldown, c.readyIn, k - 1, sessionMinutes)
                or (c.readyIn or 0)
            local step = { type = "craft", where = "any", action = c, key = c.key, itemId = c.itemId,
                spellId = c.spellId, qty = casts > 1 and 1 or c.crafts, perCraft = c.perCraft,
                makes = casts > 1 and c.perCraft or c.qty, cooldown = c.cooldown,
                castNo = casts > 1 and k or nil, casts = casts > 1 and casts or nil,
                readyAt = wait > 0 and (now or 0) + wait or nil, reagents = castReagents, gold = 0,
                depends = k == 1 and deps or nil, risk = c.riskInfo }
            if k == 1 and wait <= 0 then
                craftStep[c][1] = add(step)
            else
                firstLater[c] = firstLater[c] or k == 1
                step.later = true
                laterCasts[#laterCasts + 1] = { c = c, k = k, wait = wait, step = step }
            end
        end
    end

    collect()
    local visited = {}
    for v = 1, math.max(1, #route.stops) do
        local stop = route.stops[v]
        local side = stop and stop.side
        local function here(c)
            return castAt[c] == v
        end
        if stop then
            -- A trip step: it finishes when you open an auctioneer of that side (at once if you
            -- Follow or Replan at one).
            add({ type = "travel", where = side, start = v == 1 or nil, back = visited[side], place = stop.name,
                placeId = stop.id, minutes = stop.minutes, estimated = stop.estimated or nil, gold = 0 })
            visited[side] = true
        end
        -- Start clocks first: what you bring (held, or bought or crafted at an earlier stop) is
        -- posted before anything is bought.
        each(function(c)
            if not side or c.sink ~= side or sellAt[c] ~= v then
                return false
            elseif isHeld(c) then
                return true
            elseif isCraft(c) then
                return castAt[c] < v
            end
            return (buyAt[c] or v) < v
        end, sell)
        -- Bought items arrive by mail on Forever, so their posts come after all the buys (one
        -- mailbox trip).
        each(function(c) return side and c.src == side and buyAt[c] == v end, buy)
        -- Recipes to learn (2d part 2): bought with the rest, learned once out of the mailbox.
        each(function(c) return c.learn ~= nil and ns.Candidates.FromAH(c.learn) and here(c) end, function(c)
            local l = c.learn
            recipeBuy[c] = add({ type = "buy", where = "own", key = l.key, itemId = l.itemId, qty = 1,
                price = l.maxBuy, avgBuy = l.price, gold = -l.price, teaches = l.spellId, level = l.level,
                perDay = l.perDay, payback = l.payback, risk = c.riskInfo })
        end)
        local ahReagents, vendorReagents = reagentsAt(v)
        for _, m in ipairs(ahReagents) do
            reagentStep[m.key] = add({ type = "buy", where = "own", key = m.key, itemId = m.itemId, qty = m.qty,
                price = m.maxBuy, avgBuy = m.cost / m.qty, gold = -m.cost, reagent = true, risk = m.risk })
        end
        each(function(c)
            return side and c.src == side and buyAt[c] == v and (c.sink == "vendor" or sellAt[c] == v)
        end, sell)
        if v == 1 then
            each(function(c) return isHeld(c) and c.sink == "vendor" end, sell)
        end
        each(function(c) return c.learn ~= nil and here(c) end, function(c)
            if c.learn.trainer then
                learnStep[c] = add(Plans.TrainStep(c))
            elseif c.learn.how == "vendor" then
                learnStep[c] = add(Plans.LearnStep(c.learn, { add(Plans.RecipeVendorStep(c.learn, c.riskInfo)) }))
            else
                learnStep[c] = add(Plans.LearnStep(c.learn, { recipeBuy[c] }))
            end
        end)
        for _, vi in ipairs(vendorReagents) do
            vendorStep[vi.key] = add({ type = "vendorbuy", where = "vendor", key = vi.key, itemId = vi.itemId,
                qty = vi.qty, price = vi.price, gold = -vi.qty * vi.price, risk = vi.risk })
        end
        each(function(c) return isCraft(c) and here(c) end, craft)
        each(function(c) return isCraft(c) and here(c) and (c.sink == "vendor" or sellAt[c] == v) end, sell)
    end
    -- Later casts of cooldown recipes, soonest first, each after the cast before it, then its post.
    table.sort(laterCasts, function(a, b)
        if a.wait ~= b.wait then
            return a.wait < b.wait
        elseif a.c.spellId ~= b.c.spellId then
            return a.c.spellId < b.c.spellId
        end
        return a.k < b.k
    end)
    for _, e in ipairs(laterCasts) do
        if e.k > 1 then
            e.step.depends = { craftStep[e.c][e.k - 1] }
        end
        craftStep[e.c][e.k] = add(e.step)
        castPost(e.c, e.k, true)
    end
    return steps
end

--- Profit-weighted mean of a field over the plan's auction-house sales (not vendor sales).
local function ahMean(actions, field)
    local sum, weight = 0, 0
    for _, c in ipairs(actions) do
        if c.sink ~= "vendor" then
            local w = math.max(c.profit, 1)
            sum = sum + c[field] * w
            weight = weight + w
        end
    end
    return weight > 0 and sum / weight or 0
end

local function riskLevel(plan)
    if plan.profit <= 0 then
        return "none"
    end
    local share = plan.risk / plan.profit
    if share < 0.1 then
        return "low"
    elseif share < 0.25 then
        return "medium"
    end
    return "high"
end

local function hoursText(days)
    local h = math.max(1, math.floor(days * 24 + 0.5))
    if h < 48 then
        return h .. " h"
    end
    return string.format("%.1f days", days)
end

--- Why a plan came out empty.
--- " at medium risk or lower" when plan `kind` has a cap below high, else "".
local function capText(kind, env)
    local cap = env.riskCap and env.riskCap[kind]
    if not cap or cap == "high" then
        return ""
    end
    return " at " .. cap .. " risk or lower"
end

--- "your gold", or the settings tab's cap on it when that is less than you have.
local function goldText(env)
    local cap = env.capitalCap or 0
    if cap > 0 and cap < env.gold then
        return "the " .. ns.DataFile.FormatMoneyShort(cap) .. " you'll tie up (settings)"
    end
    return "your gold"
end

local function emptyReason(kind, env)
    if env.gold <= 0 then
        return "No gold on this character to invest"
    elseif env.learning then
        return string.format("Nothing yet: sale data is still learning (%d of %d days)", env.historyDays, env.learningDays)
    elseif capText(kind, env) ~= "" then
        return "Nothing in the current data fits this plan" .. capText(kind, env) .. ": raise Max risk"
    end
    return "Nothing in the current data fits this plan"
end

--- Up to three strengths, best fit for the plan first, and the one main risk.
local function describe(kind, plan, env)
    local money = ns.DataFile.FormatMoneyShort
    if #plan.actions == 0 then
        return {}, emptyReason(kind, env)
    end
    local facts = {}
    local vendorProfit, heldUnits, crafts = 0, 0, 0
    for _, c in ipairs(plan.actions) do
        if c.sink == "vendor" then
            vendorProfit = vendorProfit + c.profit
        end
        for _, units in pairs(c.uses or {}) do
            heldUnits = heldUnits + units
        end
        if c.kind == "craft" then
            crafts = crafts + c.crafts
        end
    end
    if heldUnits > 0 then
        facts[#facts + 1] = { "held", string.format("Uses %d item%s you already hold", heldUnits,
            heldUnits == 1 and "" or "s") }
    end
    if crafts > 0 then
        facts[#facts + 1] = { "craft", string.format("%d craft%s from your recipes", crafts, crafts == 1 and "" or "s") }
    end
    if plan.goldDays <= 1 then
        facts[#facts + 1] = { "fast", "All gold in within about " .. hoursText(plan.goldDays) }
    end
    if plan.minutes <= 15 then
        facts[#facts + 1] = { "quick", string.format("About %d min of play", math.ceil(plan.minutes)) }
    end
    if plan.minutes > 0 then
        local perHour = (plan.profit - plan.risk) / (plan.minutes / 60)
        -- After risk, like the goal: the plan window's PROFIT figure is before risk, so say so.
        facts[#facts + 1] = { "rate", money(perHour) .. " per hour played, after risk" }
    end
    if plan.profit > 0 and vendorProfit / plan.profit >= 0.5 then
        facts[#facts + 1] = { "safe", "Mostly vendor sales: no AH risk" }
    end
    if env.gold > 0 and plan.capital <= 0.2 * env.gold then
        facts[#facts + 1] = { "cheap", "Small buy-in: " .. money(plan.capital) }
    end
    if plan.capital > 0 and plan.profit / plan.capital >= 0.3 then
        facts[#facts + 1] = { "margin", string.format("%d%% return on gold spent", math.floor(100 * plan.profit / plan.capital)) }
    end
    if #plan.actions >= 5 then
        facts[#facts + 1] = { "spread", string.format("Spread over %d items", #plan.actions) }
    end

    local preference = {
        quickest = { "fast", "quick", "held", "margin", "cheap", "craft", "safe", "spread", "rate" },
        most = { "margin", "craft", "held", "spread", "safe", "fast", "rate", "cheap", "quick" },
    }
    local byId = {}
    for _, f in ipairs(facts) do
        byId[f[1]] = f[2]
    end
    local strengths = {}
    for _, id in ipairs(preference[kind]) do
        if byId[id] and #strengths < 3 then
            strengths[#strengths + 1] = byId[id]
        end
    end

    local risk
    if kind == "quickest" and not plan.reached then
        -- The goal counts profit after risk; PROFIT in the window is before it, so give both.
        local net = plan.profit - plan.risk
        if net <= 0 then
            return strengths, string.format("Can't make %s profit%s with %s and today's listings",
                money(env.goldTarget), capText(kind, env), goldText(env))
        end
        return strengths, string.format("%s after risk, short of your %s goal (%s and today's listings%s)",
            money(net), money(env.goldTarget), goldText(env), capText(kind, env) ~= "" and ("," .. capText(kind, env)) or "")
    end
    local ahActions = 0
    for _, c in ipairs(plan.actions) do
        if c.sink ~= "vendor" then
            ahActions = ahActions + 1
        end
    end
    if env.learning and ahActions > 0 then
        risk = string.format("Sale rates still learning (%d of %d days of data)", env.historyDays, env.learningDays)
    elseif env.stale then
        risk = "Data is over 6 hours old: listings may be gone"
    elseif ahActions > 0 and ahMean(plan.actions, "vol") >= 0.2 then
        risk = "Volatile prices"
    elseif ahActions > 0 and ahMean(plan.actions, "conf") < 0.4 then
        risk = "Uncertain sale rates"
    elseif plan.neutral then
        risk = "Needs a trip to the Blackwater auction house"
    elseif plan.days >= 2 then
        risk = "Slow sellers: up to " .. hoursText(plan.days)
    else
        risk = "Cheap listings may be bought before you get there"
    end
    return strengths, risk
end

-- Per-item risk reasons fire at these levels.
Plans.RISK_SWING = 0.15 -- daily price variation (vol) worth mentioning
Plans.RISK_FEW_SALES = 0.3 -- confidence below this: few sales seen
Plans.RISK_THIN = 3 -- Blackwater sales per day below this: a thin market
Plans.RISK_SLOW_DAYS = 2 -- days to sell from this on: slow

--- One action's risk for display: { level, amount (copper, the action's risk), why (reasons) }.
--- level is "none" (vendor sales), "low" / "medium" / "high" (risk as a share of the action's
--- profit, the same rule as the plan's), or "learning" while there are fewer days of history
--- than env.learningDays: then the figure mostly says the data is thin, for every item alike.
function Plans.ActionRisk(c, env)
    if c.sink == "vendor" then
        return { level = "none", amount = 0, why = { "a vendor sale: no auction house risk" } }
    end
    local amount = c.risk or 0
    if (env.historyDays or 0) < (env.learningDays or 0) then
        return { level = "learning", amount = amount, why = { string.format(
            "%d of %d days of history, so this mostly reflects too little data", env.historyDays or 0,
            env.learningDays) } }
    end
    local level = "high"
    if c.profit > 0 then
        local share = amount / c.profit
        level = share < 0.1 and "low" or share < 0.25 and "medium" or "high"
    end
    local why = {}
    if (c.vol or 0) >= Plans.RISK_SWING then
        why[#why + 1] = string.format("prices vary about %d%% from day to day", math.floor(c.vol * 100 + 0.5))
    end
    if (c.conf or 0) < Plans.RISK_FEW_SALES then
        why[#why + 1] = "few sales seen"
    end
    if c.sink == "neutral" and (c.soldPerDay or 0) < Plans.RISK_THIN then
        why[#why + 1] = "thin Blackwater market"
    end
    if (c.days or 0) >= Plans.RISK_SLOW_DAYS then
        why[#why + 1] = string.format("slow to sell (about %d days)", math.floor(c.days + 0.5))
    end
    local steady = #why == 0
    if steady then
        why[1] = "steady prices and regular sales"
    end
    -- The level is risk against profit: a thin margin (a craft whose reagents cost nearly what it
    -- sells for) makes a steady market's small swings a big share. Say so, or "high" next to
    -- "steady prices" reads as a contradiction (the user, 7 Dec 2026: Arcanite Bars).
    if level ~= "low" then
        local money = ns.DataFile.FormatMoneyShort
        why[#why + 1] = (steady and "but " or "") .. (c.profit > 0
            and string.format("a thin margin: the risk is %d%% of a %s profit", math.floor(100 * amount / c.profit + 0.5),
                money(c.profit))
            or "no profit expected after costs")
    end
    return { level = level, amount = amount, why = why }
end

--- A Train step: learn a recipe at its profession's trainer, paying there (bought and learned in
--- one step, per the spec). A trainer the recipe sources name (only some teach it) is `npc` in
--- `place` (its zone) until Travel finds it recorded; `listed`: the price is the list price.
function Plans.TrainStep(c)
    local l = c.learn
    return { type = "train", where = "trainer", key = c.key, itemId = c.itemId, qty = 1, spellId = l.spellId,
        skillLine = l.skillLine, level = l.level, price = l.price, perDay = l.perDay, payback = l.payback,
        gold = -l.price, risk = c.riskInfo, npc = l.npc, place = l.zone, named = l.npc and true or nil,
        listed = l.listed }
end

--- A Buy from vendor step for a recipe item (learn entry `l`, how = "vendor"): at a merchant you
--- recorded selling it, or the NPC the recipe sources name (`npc` in `place`, its zone, until
--- Travel finds it recorded). `listed`: the list price; `limited`: limited stock.
function Plans.RecipeVendorStep(l, risk)
    return { type = "vendorbuy", where = "vendor", key = l.key, itemId = l.itemId, qty = 1, price = l.price,
        gold = -l.price, teaches = l.spellId, level = l.level, perDay = l.perDay, payback = l.payback,
        skillLine = l.skillLine, npc = l.npc, place = l.zone, named = l.npc and true or nil, listed = l.listed,
        limited = l.limited, risk = risk }
end

--- A Learn step: use recipe item of learn entry `l`, after `depends` (its buy); `held`: where a
--- recipe item you already have is ("bags", "bank", "mail", "warband"); `bought`: "ah" (it comes
--- by mail) or "vendor" (straight into your bags).
function Plans.LearnStep(l, depends)
    local held = l.how == "held"
    return { type = "learn", where = "bags", key = l.key, itemId = l.itemId, qty = 1, spellId = l.spellId,
        level = l.level, perDay = l.perDay, payback = l.payback, gold = 0,
        held = held and (l.held or "bags") or nil, bought = not held and (l.how == "vendor" and "vendor" or "ah") or nil,
        depends = depends }
end

Plans.LEVEL_BUY_STRETCH = 1.25 -- the most to pay for a leveling reagent: its value plus a quarter

--- A recipe learned while leveling (a Leveling.Path `learn` entry): train it, or learn the
--- recipe item bought earlier (`buyIndex`), once the skill allows; after `after` (a step index).
local function learnStepFor(l, buyIndex, after)
    local depends = { after }
    if l.trainer then
        local train = Plans.TrainStep({ learn = l })
        train.perDay, train.payback, train.depends = nil, nil, depends
        return train
    end
    depends[#depends + 1] = buyIndex
    local learn = Plans.LearnStep(l, depends)
    learn.perDay, learn.payback = nil, nil
    return learn
end

--- The key of the step buying a rank's book (`buyOf`).
local function rankKey(r)
    return "rank:" .. r.skillLine .. ":" .. r.tier
end

--- A Rank step (a Leveling.Path `ranks` entry), after `after`: train it (paid at the trainer),
--- read its book (bought on the AH, `buyIndex`, or from its vendor, paid there), or do its
--- quest (its items bought with the reagents). Done when the profession's maximum reaches `to`.
local function rankStepFor(r, buyIndex, after)
    local depends = { after }
    depends[#depends + 1] = buyIndex
    local items
    if r.items then
        items = {}
        for key, it in pairs(r.items) do
            items[#items + 1] = { itemId = tonumber(key), qty = it.units }
        end
        table.sort(items, function(a, b) return a.itemId < b.itemId end)
    end
    local where = r.how == "trainer" and "trainer" or r.how == "quest" and "quest" or r.fromAH and "bags" or "vendor"
    local paidThere = r.how == "trainer" or (r.how == "book" and not r.fromAH)
    -- Only one NPC trains it or sells its book (Artisan, Expert Enchanting, Cooking's and First
    -- Aid's books): the trip goes to them (`named`, as for a Train step the recipe sources name),
    -- not to whichever trainer of the profession you recorded.
    local named = paidThere and r.npc ~= nil
    return { type = "rank", where = where, how = r.how, skillLine = r.skillLine, tier = r.tier, from = r.at,
        to = r.to, qty = 1, itemId = r.itemId, price = r.price, costKnown = r.known, level = r.level, items = items,
        gold = paidThere and -r.price or 0, depends = depends, npc = named and r.npc or nil,
        place = named and r.zone or nil, named = named or nil }
end

--- A Craft step making a tool leveling needs (a Leveling.Path `tools` entry, how == "craft": one
--- cast) or a reagent it crafts (a `crafts` entry: `casts` casts, `reagentFor` the recipe using
--- it), after `after` (the step learning its recipe, or the stretch before) and the reagent buys
--- (`needs`). Its reagents were bought with the leveling reagents.
local function toolStepFor(t, needs, after)
    local depends = { after }
    for _, d in ipairs(needs) do
        depends[#depends + 1] = d
    end
    local casts, makes = t.casts or 1, t.makes or 1
    local reagents = {}
    for key, u in pairs(t.reagents or {}) do
        reagents[#reagents + 1] = { itemId = tonumber(key), need = u.units * casts, bought = 0 }
    end
    table.sort(reagents, function(a, b) return a.itemId < b.itemId end)
    local tool = not t.casts
    return { type = "craft", where = "any", key = t.key, itemId = t.itemId, spellId = t.spellId, qty = casts,
        perCraft = makes, makes = math.floor(casts * makes), reagents = reagents, gold = 0, tool = tool or nil,
        toolFor = tool and t.forSpell or nil, reagentFor = not tool and t.forSpell or nil, depends = depends }
end

--- Level steps for `path` (Leveling.Path): one per stretch between recipes learned, tools made
--- and ranks gained on the way, each followed by learning the next recipe, making the next tool
--- or gaining the next rank (at one skill: a rank, then recipes, then tools, so a tool's recipe
--- comes before it). `buyOf[spellId]` is the step buying a recipe item, `buyOf[rankKey(r)]` a
--- rank's book; `needs` the reagent buy steps (bought tools among them). Returns the last step's index.
local function addLevelSteps(add, path, buyOf, needs, after)
    local events = {}
    for _, r in ipairs(path.ranks or {}) do
        events[#events + 1] = { at = r.at, rank = r, order = r.tier }
    end
    for _, l in ipairs(path.learn) do
        events[#events + 1] = { at = l.at, learn = l, order = 10 + l.spellId }
    end
    for i, t in ipairs(path.tools or {}) do
        if t.how == "craft" then
            events[#events + 1] = { at = t.at, tool = t, order = 1e9 + i } -- after every recipe (spell ids < 1e9)
        end
    end
    for i, c in ipairs(path.crafts or {}) do
        events[#events + 1] = { at = c.at, tool = c, order = 2e9 + i } -- crafted reagents last, after tools
    end
    table.sort(events, function(a, b)
        if a.at ~= b.at then
            return a.at < b.at
        end
        return a.order < b.order
    end)
    local bounds = { path.from }
    for _, e in ipairs(events) do
        if e.at > bounds[#bounds] then
            bounds[#bounds + 1] = e.at
        end
    end
    bounds[#bounds + 1] = path.to
    local last = after
    -- Each step at a skill also waits for the Level step reaching it, not only the step before
    -- it: done out of order (a recipe trained early, one already known), that one no longer holds
    -- the rest back (17 Dec 2026, the user at 150: with Runed Golden Rod trained early, Train
    -- Lesser Agility, at 160, was ready next to Kitta Firewind, who can't teach it yet).
    local reached
    local function atSkill(step)
        if reached and step.depends[1] ~= reached then
            table.insert(step.depends, 2, reached)
        end
        return step
    end
    local li = 1
    for b = 1, #bounds - 1 do
        local from, to = bounds[b], bounds[b + 1]
        while events[li] and events[li].at <= from do
            local e = events[li]
            if e.rank then
                last = add(atSkill(rankStepFor(e.rank, buyOf[rankKey(e.rank)], last)))
            elseif e.tool then
                last = add(atSkill(toolStepFor(e.tool, needs, last)))
            else
                last = add(atSkill(learnStepFor(e.learn, buyOf[e.learn.spellId], last)))
            end
            li = li + 1
        end
        local segments = {}
        for _, s in ipairs(path.segments) do
            if s.to > from and s.from < to then
                local share = (math.min(s.to, to) - math.max(s.from, from)) / (s.to - s.from)
                segments[#segments + 1] = { spellId = s.spellId, itemId = s.itemId, from = math.max(s.from, from),
                    to = math.min(s.to, to), casts = math.max(1, math.floor(s.casts * share + 0.5)) }
            end
        end
        local depends = { last }
        for _, d in ipairs(needs) do
            depends[#depends + 1] = d
        end
        last = add({ type = "level", where = "any", skillLine = path.skillLine, from = from, to = to, qty = to - from,
            segments = segments, itemId = segments[1] and segments[1].itemId, gold = 0, depends = depends })
        reached = last
    end
    return last
end

--- The Investments plan's steps: train what trainers teach (one stop each); then at your AH buy
--- each recipe and what leveling needs; learn the recipes once out of the mailbox; buy vendor
--- reagents; then for each leveling bundle, level (learning recipes on the way) and learn what
--- it unlocks. Crafting with them is left to the other plans, which use what you know. Leveling
--- reagents you hold are used first (`held`, Holdings.Merge: where they are; those not in your
--- bags are collected first), only the rest bought.
local function investSteps(plan, env, held)
    local steps = {}
    local function add(step)
        steps[#steps + 1] = step
        step.index = #steps
        return step.index
    end
    -- Stops (11 Dec 2026, the user: next to Kendor Kabonka, the plan bought his recipe at step 8,
    -- after the AH): each trainer, the AH visit (its recipes, ranks' books and leveling reagents,
    -- then learning its recipes), each vendor, ordered nearest first from where you stand when
    -- travel can be estimated (Travel.NearestFirst; else trainers, the AH, vendors, as before).
    -- Recipes you hold are learned first, anywhere; leveling comes last, once everything is bought.
    local fromAH, bundles, trainCs = {}, {}, {}
    local vendorRecipes, heldRecipes = {}, {}
    for _, c in ipairs(plan.actions) do
        if c.leveling then
            bundles[#bundles + 1] = c
        elseif c.learn.trainer then
            trainCs[#trainCs + 1] = c
        elseif c.learn.how == "vendor" then
            vendorRecipes[#vendorRecipes + 1] = c.learn
        elseif c.learn.how == "held" then
            heldRecipes[#heldRecipes + 1] = c.learn
        else
            fromAH[#fromAH + 1] = c
        end
    end
    -- What the AH must sell: recipes (simple and leveling ones) and leveling reagents.
    local recipeBuys, reagents, reagentOrder, vendorItems, vendorOrder, rankBuys = {}, {}, {}, {}, {}, {}
    for _, c in ipairs(fromAH) do
        recipeBuys[#recipeBuys + 1] = c.learn
    end
    for _, c in ipairs(bundles) do
        for _, r in ipairs(c.leveling.ranks or {}) do
            if r.fromAH then
                rankBuys[#rankBuys + 1] = r
            end
        end
        for _, l in ipairs(c.leveling.learn) do
            if ns.Candidates.FromAH(l) then
                recipeBuys[#recipeBuys + 1] = l
            elseif l.how == "vendor" then
                vendorRecipes[#vendorRecipes + 1] = l
            end
        end
        if c.learn and ns.Candidates.FromAH(c.learn) then
            recipeBuys[#recipeBuys + 1] = c.learn
        elseif c.learn and c.learn.how == "vendor" then
            vendorRecipes[#vendorRecipes + 1] = c.learn
        end
        local keys = {}
        for key in pairs(c.leveling.reagents) do
            keys[#keys + 1] = key
        end
        table.sort(keys)
        for _, key in ipairs(keys) do
            local u = c.leveling.reagents[key]
            local into, order = reagents, reagentOrder
            if u.vendor then
                into, order = vendorItems, vendorOrder
            end
            if not into[key] then
                into[key] = { key = key, units = 0, price = u.price, pool = 0 }
                order[#order + 1] = into[key]
            end
            into[key].units = into[key].units + u.units
            into[key].pool = math.max(into[key].pool, u.pool or 0) -- the same units, whichever bundle
        end
    end
    -- Held units first: what's left of each is bought. Those not in your bags are collected
    -- before anything else (Collect steps, as in the other plans).
    local uses = {}
    for _, list in ipairs({ reagentOrder, vendorOrder }) do
        for _, r in ipairs(list) do
            r.held = math.min(math.ceil(r.units), r.pool)
            if r.held > 0 then
                uses[r.key] = r.held
            end
        end
    end
    local buyOf, reagentSteps = {}, {}
    local after
    local collected = {}
    for _, indices in pairs(addCollects(add, uses, held)) do
        for _, i in ipairs(indices) do
            collected[i] = true
        end
    end
    for i in pairs(collected) do
        reagentSteps[#reagentSteps + 1] = i
    end
    table.sort(reagentSteps)
    for _, l in ipairs(heldRecipes) do
        add(Plans.LearnStep(l, {}))
    end
    local stops = {}
    for _, c in ipairs(trainCs) do
        stops[#stops + 1] = { place = function() return env and ns.Travel.WhereToTrain(env, c.learn) end,
            emit = function() add(Plans.TrainStep(c)) end }
    end
    local toBuy = {}
    for _, r in ipairs(reagentOrder) do
        if math.ceil(r.units) - r.held > 0 then
            toBuy[#toBuy + 1] = r
        end
    end
    if #recipeBuys > 0 or #toBuy > 0 or #rankBuys > 0 or #fromAH > 0 then
        stops[#stops + 1] = { place = function() return env and ns.Travel.NearestAuction(env, "own") end, emit = function()
            after = add({ type = "travel", where = "own", start = true, gold = 0 })
            -- A rank's book: worth up to the AH stretch over its vendor's price (else the vendor).
            for _, r in ipairs(rankBuys) do
                buyOf[rankKey(r)] = add({ type = "buy", where = "own", key = r.key, itemId = r.itemId, qty = 1,
                    price = math.max(r.price, ns.Ranks.BOOK_AH_STRETCH * (r.vendorPrice or r.price)), avgBuy = r.price,
                    gold = -r.price, rank = r.tier })
            end
            for _, l in ipairs(recipeBuys) do
                buyOf[l.spellId] = add({ type = "buy", where = "own", key = l.key, itemId = l.itemId, qty = 1,
                    price = l.maxBuy or math.floor(ns.Candidates.RECIPE_STRETCH * l.price), avgBuy = l.price,
                    gold = -l.price, teaches = l.spellId, level = l.level, perDay = l.perDay, payback = l.payback })
            end
            for _, r in ipairs(toBuy) do
                local units = math.ceil(r.units) - r.held
                reagentSteps[#reagentSteps + 1] = add({ type = "buy", where = "own", key = r.key, itemId = tonumber(r.key),
                    qty = units, price = math.ceil(Plans.LEVEL_BUY_STRETCH * r.price), avgBuy = r.price,
                    gold = -units * r.price, reagent = true })
            end
            for _, c in ipairs(fromAH) do
                add(Plans.LearnStep(c.learn, { buyOf[c.learn.spellId] }))
            end
        end }
    end
    -- Recipes from vendors: bought there, learned at once unless leveling needs them later.
    local simpleVendor = {}
    for _, c in ipairs(plan.actions) do
        if not c.leveling and c.learn and c.learn.how == "vendor" then
            simpleVendor[c.learn] = true
        end
    end
    for _, l in ipairs(vendorRecipes) do
        stops[#stops + 1] = { place = function() return env and ns.Travel.WhereToLearn(env, l) end, emit = function()
            buyOf[l.spellId] = add(Plans.RecipeVendorStep(l))
            if simpleVendor[l] then
                add(Plans.LearnStep(l, { buyOf[l.spellId] }))
            end
        end }
    end
    if env then
        stops = ns.Travel.NearestFirst(env, stops, function(stop) return stop.place() end)
    end
    for _, stop in ipairs(stops) do
        stop.emit()
    end
    for _, v in ipairs(vendorOrder) do
        local units = math.ceil(v.units) - v.held
        if units > 0 then
            reagentSteps[#reagentSteps + 1] = add({ type = "vendorbuy", where = "vendor", key = v.key,
                itemId = tonumber(v.key), qty = units, price = v.price, gold = -units * v.price })
        end
    end
    for _, c in ipairs(bundles) do
        local last = addLevelSteps(add, c.leveling, buyOf, reagentSteps, after)
        local l = c.learn
        if not l then -- leveling alone (/fahp level): nothing unlocked to learn
            break
        elseif l.trainer then
            local train = Plans.TrainStep(c)
            train.depends = { last }
            add(train)
        else
            add(Plans.LearnStep(l, { last, buyOf[l.spellId] }))
        end
    end
    return steps
end

--- A plan that only levels a profession (/fahp level): buy what it needs (`held`, Holdings.Merge:
--- what you hold and where, used first), then level.
function Plans.LevelPlan(path, title, held)
    local plan = { kind = "level", title = title, actions = {}, profit = -math.max(0, path.cost), risk = 0,
        capital = path.spend, minutes = path.minutes, days = 0, goldDays = 0, neutral = false, strengths = {},
        riskLevel = "none" }
    plan.steps = investSteps({ actions = { { leveling = path } } }, nil, held)
    plan.mainRisk = "Skill-up chances are the community's formula, not Blizzard's"
    for _, r in ipairs(path.ranks or {}) do
        if not r.known then
            plan.mainRisk = string.format("%s's training cost isn't known yet (counted as nothing): the trainer shows"
                .. " it", r.name)
            break
        end
    end
    return plan
end

--- Strengths and main risk of the Investments plan.
local function describeInvest(plan, env)
    local money = ns.DataFile.FormatMoneyShort
    if #plan.actions == 0 then
        if not next(env.professions or {}) then
            return {}, "Open each profession window once, so the addon knows which recipes you have"
        end
        return {}, string.format("No recipe for your professions is on your AH and pays back within %d days",
            env.paybackDays or 0)
    end
    local strengths = {
        string.format("Pays for itself in about %s", plan.payback < 1 and "a day"
            or string.format("%d days", math.ceil(plan.payback))),
        "Then about " .. money(plan.perDay) .. " a day after risk",
        string.format("%d recipe%s for your professions", #plan.actions, #plan.actions == 1 and "" or "s"),
    }
    for _, c in ipairs(plan.actions) do
        if c.leveling then
            -- Leveling first is what a reader most needs to know.
            strengths[3] = string.format("Levels a profession %d to %d first (about %d casts)", c.leveling.from,
                c.leveling.to, c.leveling.casts)
            break
        end
    end
    local risk = "Assumes you craft and sell every day at today's prices"
    if env.learning then
        risk = string.format("Sale rates still learning (%d of %d days of data): profit per day is a rough guess",
            env.historyDays, env.learningDays)
    end
    return strengths, risk
end

local function finish(kind, plan, env, extra)
    plan.kind = kind
    plan.title = Plans.TITLES[kind]
    for _, c in ipairs(plan.actions) do
        c.riskInfo = Plans.ActionRisk(c, env)
    end
    if kind == "invest" then
        plan.steps = investSteps(plan, env, env.held)
        plan.riskLevel = riskLevel(plan)
        plan.strengths, plan.mainRisk = describeInvest(plan, env)
        return plan
    end
    plan.riskCap = Plans.RISK_CAPPED[kind] and (env.riskCap and env.riskCap[kind] or "high") or nil
    if plan.route then
        plan.neutral = false
        for _, stop in ipairs(plan.route.stops) do
            plan.neutral = plan.neutral or stop.side == "neutral"
        end
    end
    plan.steps = layoutSteps(plan, env.held, env.now, env.sessionMinutes)
    plan.riskLevel = riskLevel(plan)
    plan.strengths, plan.mainRisk = describe(kind, plan, env)
    for k, v in pairs(extra or {}) do
        plan[k] = v
    end
    return plan
end

--- Deadline's play time today: one session (env.sessionMinutes, /fahp set session), in minutes.
--- Selling still runs over the whole window; you Replan next session with newer data.
function Plans.PlayMinutes(env)
    return env.sessionMinutes or ns.Candidates.SESSION_MINUTES
end

--- Build all the plans (Plans.ORDER).
--- env = { data, own, neutral (house tables), gold, goldTarget, windowDays,
---         riskCap ({ quickest, most } = "low" | "medium" | "high": the highest risk a step
---         may have; nil = high), sessionMinutes (cooldown casts; Deadline's play time today),
---         travelMinutes, historyDays,
---         learningDays, learning, stale,
---         skip = { ["key@own|neutral"] = true } (buys not to plan),
---         held (Holdings.Merge), reserve ({ [key] = units the followed plan sells already}),
---         known ({ [spellId] = true }), ready ({ [spellId] = false }: on cooldown, wait unknown),
---         readyAt ({ [spellId] = time } while on cooldown), now,
---         capitalCap (most gold Quickest and Deadline may tie up; 0 / nil = all of it),
---         minProfit, stations (Candidates.Context) }
--- goldTarget is profit to make, not a balance to reach. Copper throughout.
function Plans.BuildAll(env)
    local Candidates = ns.Candidates
    local cache, shortlist = {}, nil
    local skip = env.skip or {}
    local function candidatesFor(days)
        if not cache[days] then
            local ctx = Candidates.Context(env.data, env.own, env.neutral, days, env)
            shortlist = shortlist or Candidates.Shortlist(ctx) -- the same for every window
            -- Buys you skipped ("key@house") stay out until newer data (Core.lua decides).
            local list = {}
            for _, c in ipairs(Candidates.Generate(ctx, shortlist)) do
                if not skip[c.key .. "@" .. c.src] then
                    list[#list + 1] = c
                end
            end
            -- Selling and crafting from what you hold (2c).
            for _, c in ipairs(Candidates.FromHoldings(ctx)) do
                list[#list + 1] = c
            end
            -- Recipes to learn from the AH or a trainer, valued as the craft they unlock over the
            -- window less their price (2d part 2): in Quickest too (the user, 7 Dec 2026), where
            -- one gets in only when it's among the fastest money; what the recipe earns after
            -- the window isn't counted.
            for _, c in ipairs(Candidates.Learning(ctx)) do
                list[#list + 1] = c
            end
            cache[days] = { ctx = ctx, list = list }
        end
        return cache[days].ctx, cache[days].list
    end
    -- The settings tab's "Most gold to tie up" caps what Quickest and Deadline spend; Deadline's
    -- score counts shares of that, not of all your gold.
    local gold = env.gold
    if (env.capitalCap or 0) > 0 then
        gold = math.min(gold, env.capitalCap)
    end
    local plans = {}
    local Travel = ns.Travel
    local function limits(kind, t)
        local cap = env.riskCap and env.riskCap[kind]
        if cap and cap ~= "high" then
            t.allow = function(c) return Plans.WithinRisk(c, env, cap) end
        end
        return t
    end

    -- Quickest X gold: the shortest selling window whose plan reaches the target (expected
    -- profit after risk), within the gold you have. Within a window, fastest money first.
    local quickest
    for _, days in ipairs(Plans.QUICKEST_WINDOWS) do
        local ctx, list = candidatesFor(days)
        local plan = pick(ctx, list, function(c)
            return adjusted(c) / (math.max(c.goldDays, Plans.QUICKEST_MIN_DAYS) + c.minutes / 1440 + 0.05)
        end, limits("quickest", { capital = gold, target = env.goldTarget }))
        quickest = plan
        if plan.profit - plan.risk >= env.goldTarget then
            plan.reached = true
            break
        end
    end
    -- Travel doesn't change when Quickest's gold is in (days of selling against minutes of
    -- travel), so it goes the quickest way its actions allow, counted in its play time.
    quickest.route = Travel.Cheapest(env, quickest.actions)
    quickest.minutes = quickest.minutes + quickest.route.minutes
    quickest.todayMinutes = quickest.todayMinutes + quickest.route.minutes
    plans.quickest = finish("quickest", quickest, env, { target = env.goldTarget })

    -- Most gold by X time: most profit over the window within your gold and today's session
    -- (Plans.PlayMinutes; cooldown casts on later days don't use it, Plans.TodayMinutes); you
    -- Replan next session. Ranked by profit after risk per share of both used: profit /
    -- (capital / gold + minutes / session), all its minutes, later casts too: they're still
    -- your time (the user, 7 Dec 2026). Per gold alone, small held sales filled the plan and a
    -- 10g Arcanite transmute never got in; without later casts' minutes, two 1 h transmutes
    -- worth 20s and 30s filled the Later section with 22 steps.
    -- It may also learn a recipe whose crafts pay it back within the window (2d part 2).
    -- Travel takes play time, so Deadline is planned on each route shape (Travel.SHAPES, each
    -- the quickest way from where you stand) and keeps the most profit after risk (the fewest
    -- minutes on a tie): next to Gadgetzan, Blackwater first; in Stormwind, a Blackwater trip
    -- must earn its minutes (location-aware planning, the user, 7 Dec 2026).
    local ctx, list = candidatesFor(env.windowDays)
    local play = Plans.PlayMinutes(env)
    local function score(c)
        return adjusted(c) / math.max(c.capital / math.max(gold, 1) + c.minutes / play, 1e-9)
    end
    local most
    for i, shape in ipairs(Travel.Shapes(env)) do
        local route = Travel.Route(env, shape)
        if i == 1 or route.minutes < play then
            local plan = pick(ctx, list, score, limits("most", { capital = gold, minutes = play, route = route,
                detours = function(c) return Travel.Detours(env, route, c) end }))
            -- Visits it doesn't use are dropped, and so are their minutes.
            plan.route = Travel.Route(env, Travel.Trim(shape, plan.actions))
            plan.minutes = plan.minutes - route.minutes + plan.route.minutes
            plan.todayMinutes = plan.todayMinutes - route.minutes + plan.route.minutes
            local net, bestNet = plan.profit - plan.risk, most and most.profit - most.risk
            if not most or net > bestNet or (net == bestNet and plan.minutes < most.minutes) then
                most = plan
            end
        end
    end
    plans.most = finish("most", most, env, { windowDays = env.windowDays, playMinutes = play })

    plans.invest = Plans.Investments(env)
    plans.level = Plans.Leveling(env)
    -- Vendor, trainer and bank steps where they're done, with trips to those further away
    -- (location-aware planning, Part B).
    for _, kind in ipairs(Plans.ORDER) do
        local plan = plans[kind]
        -- Deadline counted its trips while choosing; placing the steps counts them for real.
        if (plan.detourMinutes or 0) > 0 then
            plan.minutes = plan.minutes - plan.detourMinutes
            plan.todayMinutes = plan.todayMinutes and plan.todayMinutes - plan.detourMinutes
        end
        Travel.PlaceSteps(env, plan)
    end
    return plans
end

--- The skill a profession is leveled to by default: its maximum, or once there, the next
--- rank's maximum (at most `reach`, Leveling.Reach).
function Plans.DefaultLevelTarget(rank, max, reach)
    if rank < max then
        return max
    end
    return math.min(reach, max + ns.Ranks.POINTS)
end

--- "; Artisan at 225 (quest)": the ranks a path gains, for one-line summaries.
function Plans.RankNote(path)
    local parts = {}
    for _, r in ipairs(path.ranks or {}) do
        parts[#parts + 1] = string.format("%s at %d (%s)", r.name, r.at, r.how)
    end
    return #parts > 0 and ("; " .. table.concat(parts, ", ")) or ""
end

--- The Leveling tab's plan: a line per crafting profession (`professions`: { skillLine, name,
--- rank, max, path summary or why not }) and the path for the selected one (env.levelSkillLine,
--- else the first that can still level) to env.levelTarget (0: Plans.DefaultLevelTarget; more
--- than the next ranks reach: as far as they do), laid out like /fahp level's
--- (Plans.LevelPlan), gaining ranks on the way. Its steps are empty, with mainRisk saying why,
--- when nothing can be planned.
function Plans.Leveling(env)
    local ctx = ns.Candidates.Context(env.data, env.own, env.neutral, Plans.INVEST_DAYS, env)
    local money = ns.DataFile.FormatMoneyShort
    local lines, selectedLine, firstLine = {}, nil, nil
    for _, p in ipairs(env.professionList or {}) do
        ns.Market.Pause()
        local sl = tonumber(p.skillLine)
        local rank = env.professions and env.professions[sl]
        local max = env.professionMax and env.professionMax[sl] or p.max
        local line = { skillLine = sl, name = p.name, rank = rank or p.rank, max = max }
        local reach, why = ns.Leveling.Reach(ctx, sl)
        reach = reach or max
        if not rank then
            line.text = "open its window once so plans know your recipes"
        elseif rank >= reach then
            line.text = rank >= ns.Ranks.TOP and string.format("at the top (%d)", rank)
                or string.format("at its maximum (%d): %s", max, why or "no next rank known")
        else
            local selected = sl == env.levelSkillLine
            local to = Plans.DefaultLevelTarget(rank, max, reach)
            if selected and (env.levelTarget or 0) > rank then
                to = math.min(env.levelTarget, reach)
            end
            local path, stuck = ns.Leveling.Path(ctx, sl, rank, to)
            local short
            if not path and stuck > rank then
                -- Plan as far as a recipe gives points, and say where it stops.
                path, short = ns.Leveling.Path(ctx, sl, rank, stuck), stuck
                to = stuck
            end
            line.path, line.to = path, to
            if path then
                line.text = string.format("to %d: about %d casts, %s %s%s%s", to, path.casts,
                    path.cost >= 0 and "costs" or "makes", money(math.abs(path.cost)), Plans.RankNote(path),
                    short and string.format(" (no recipe you know or have seen gives a point past %d, or your AH"
                        .. " lists too few of their reagents)", short) or "")
                firstLine = firstLine or line
            else
                line.text = string.format("no recipe you know or have seen gives a point at %d", stuck)
            end
        end
        if line.skillLine == env.levelSkillLine then
            selectedLine = line
        end
        lines[#lines + 1] = line
    end
    local chosen = selectedLine or firstLine
    local plan
    if chosen and chosen.path then
        plan = Plans.LevelPlan(chosen.path, "Leveling", env.held)
        plan.skillLine, plan.target = chosen.skillLine, chosen.to
        local learned = #chosen.path.learn
        plan.strengths = {
            string.format("%s %d to %d in about %d casts", chosen.name, chosen.rank, chosen.to, chosen.path.casts),
            chosen.path.cost >= 0 and ("Costs about " .. money(chosen.path.cost) .. " net of what you craft")
                or ("Comes out about " .. money(-chosen.path.cost) .. " ahead"),
            learned > 0 and string.format("Learns %d recipe%s on the way", learned, learned == 1 and "" or "s") or nil,
        }
        for _, r in ipairs(chosen.path.ranks or {}) do
            table.insert(plan.strengths, #plan.strengths + 1, string.format("Gains %s at %d", r.name, r.at))
        end
        plan.path = chosen.path
    else
        plan = { actions = {}, steps = {}, profit = 0, risk = 0, capital = 0, minutes = 0, days = 0, goldDays = 0,
            strengths = {}, riskLevel = "none", skillLine = chosen and chosen.skillLine,
            mainRisk = chosen and (chosen.name .. ": " .. chosen.text)
                or (#lines == 0 and "Open your profession windows once so plans know your professions"
                or "Nothing to level: see each profession above") }
    end
    plan.kind, plan.title, plan.professions = "level", "Leveling", lines
    for _, line in ipairs(lines) do
        line.selected = plan.skillLine == line.skillLine
    end
    return plan
end

--- The Investments plan: every recipe you could buy on your AH and learn (Candidates.Learnable),
--- valued by a week of crafting with it at its best sink (profit after risk a day), kept when
--- it pays back within env.paybackDays (default 14), quickest payback first, up to
--- Plans.INVEST_MAX and within your gold. Each recipe's max price is what still pays back in
--- time (at most twice its lowest listing).
function Plans.Investments(env)
    local Candidates = ns.Candidates
    local ctx = Candidates.Context(env.data, env.own, env.neutral, Plans.INVEST_DAYS, env)
    local limit = env.paybackDays or 14
    local options = {}
    for _, recipe in ipairs(Candidates.Learnable(ctx)) do
        ns.Market.Pause()
        local best
        for _, sink in ipairs({ "own", "neutral", "vendor" }) do
            local c = (sink == "vendor" or ctx.houses[sink]) and Candidates.EvaluateLearn(ctx, recipe, sink)
            if c and (not best or c.learn.perDay > best.learn.perDay) then
                best = c
            end
        end
        if best and best.learn.payback <= limit then
            best.learn.maxBuy = math.floor(math.min(Candidates.RECIPE_STRETCH * recipe.price, best.learn.perDay * limit))
            options[#options + 1] = best
        end
    end
    -- Leveling to a recipe that pays (2d part 2): level, learn it, craft.
    for _, c in ipairs(ns.Leveling.Unlocks(ctx)) do
        if c.learn.payback <= limit then
            -- At most what still pays back in time, the leveling on the way counted (as above).
            c.learn.maxBuy = math.floor(math.min(Candidates.RECIPE_STRETCH * c.learn.price,
                c.learn.perDay * limit - math.max(0, c.leveling and c.leveling.cost or 0)))
            options[#options + 1] = c
        end
    end
    table.sort(options, function(a, b)
        if a.learn.payback ~= b.learn.payback then
            return a.learn.payback < b.learn.payback
        end
        return a.spellId < b.spellId
    end)
    local plan = { actions = {}, profit = 0, risk = 0, capital = 0, minutes = 0, days = 0, goldDays = 0,
        neutral = false, perDay = 0, payback = 0 }
    local cost = 0 -- net of resale: what the payback repays
    for _, c in ipairs(options) do
        local spend = c.learn.spend or c.learn.price
        if #plan.actions < Plans.INVEST_MAX and plan.capital + spend <= env.gold then
            plan.actions[#plan.actions + 1] = c
            plan.capital = plan.capital + spend
            cost = cost + (c.learn.total or c.learn.price)
            plan.perDay = plan.perDay + c.learn.perDay
            plan.profit = plan.profit + c.profit - (c.leveling and math.max(0, c.leveling.cost) or 0)
            plan.risk = plan.risk + c.risk
            plan.minutes = plan.minutes + Candidates.BUY_MINUTES + Candidates.LEARN_MINUTES
                + (c.leveling and c.leveling.minutes or 0)
        end
    end
    plan.payback = plan.perDay > 0 and cost / plan.perDay or 0
    return finish("invest", plan, env, { paybackDays = limit })
end

local HUBS = { travel = true, level = true } -- steps that only order others: not followed through

--- The steps tied to step `index` of `steps` (a plan's or a followed run's, by `depends`): what it
--- needs, all the way back (a craft's reagent buys and its Learn step), and what needs it, all the
--- way on (a buy's crafts and their posts), as a set of indices without `index` itself. Trips
--- and Level steps are included but not followed through: leveling chains every step to the
--- one before it, and a trip comes before everything bought there.
function Plans.Related(steps, index)
    local needed = {}
    for i, s in ipairs(steps) do
        for _, d in ipairs(s.depends or {}) do
            needed[d] = needed[d] or {}
            needed[d][#needed[d] + 1] = i
        end
    end
    local related = {}
    local function walk(i, next)
        for _, j in ipairs(next(i)) do
            if j ~= index and not related[j] and steps[j] then
                related[j] = true
                if not HUBS[steps[j].type] then
                    walk(j, next)
                end
            end
        end
    end
    walk(index, function(i) return steps[i].depends or {} end)
    walk(index, function(i) return needed[i] or {} end)
    return related
end

return Plans
