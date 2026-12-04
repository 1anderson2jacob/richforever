-- The four plans (docs/spec.md, "How each plan chooses"): each is a greedy knapsack over the
-- candidate actions under the plan's own score and limits, then laid out as ordered steps.
-- Pure Lua 5.1 (no WoW API).

local _, ns = ...
ns = ns or {}

local Plans = {}
ns.Plans = Plans

Plans.ORDER = { "quickest", "most", "lowrisk", "perhour", "invest" }
Plans.TITLES = {
    quickest = "Quickest gold",
    most = "Most gold by deadline",
    lowrisk = "Low risk, low capital",
    perhour = "Best gold per hour",
    invest = "Investments",
}
-- The Investments plan (2d part 2): recipes to buy on your AH and learn, valued by a week of
-- crafting with them, those that pay back within env.paybackDays, quickest payback first.
Plans.INVEST_DAYS = 7
Plans.INVEST_MAX = 10

Plans.MAX_ACTIONS = 20
-- Default round trip to a Blackwater AH (about 8 min from Stormwind to Booty Bay and back, per the user). It
-- depends on where you are and which neutral AH is closest, so env.travelMinutes overrides it
-- (/fahp set travel).
Plans.TRAVEL_MINUTES = 8
Plans.QUICKEST_WINDOWS = { 1, 2, 3, 5, 7 } -- days tried, shortest first
-- The quickest plan scores profit per day until the gold is in hand (c.goldDays: the last cast,
-- the sale, an hour in the mail for AH gold), counting every action as at least this long: an
-- 8 h auction, the shortest post the planner makes (Market.SHORT_POST_HOURS; the user, 3 Dec
-- 2026). Counted as 0 days, a vendor sale's score dwarfed far bigger AH sales of the same item
-- (3 Dec 2026: Gold Bars from Iron to Gold went to a vendor for 33s instead of the AH for 71s
-- after risk).
Plans.QUICKEST_MIN_DAYS = 8 / 24
Plans.SHORT_DAYS = 2 -- selling window for the low-risk and per-hour plans
Plans.LOWRISK = { minSellThru = 0.5, maxVol = 0.15, minConf = 0.3, capitalShare = 0.25 }

local function adjusted(c)
    return c.profit - c.risk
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
--- craft buys as a reagent is left out, and so is a second cast in a cooldown category.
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
    -- days: the slowest sale (risk, "slow sellers"); goldDays: when all the gold is in hand.
    local plan = { actions = {}, profit = 0, risk = 0, capital = 0, minutes = 0, days = 0, goldDays = 0,
        neutral = false }
    local buys, sells = {}, {}
    for _, entry in ipairs(order) do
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
        if not buys[buyKey] and (c.sink == "vendor" or not sells[sellKey]) and not (cd and cooldowns[cd])
            and not (c.src == "own" and state.taken[c.key]) and not holding then
            if c.kind == "craft" or c.kind == "held" then
                c = reevaluate(ctx, c, nil, state)
            end
            local room = (limits.capital or math.huge) - plan.capital
            if c and c.capital > room and room > 0 then
                local per = c.capital / (c.crafts or c.qty)
                c = reevaluate(ctx, c, math.floor(room / per), state)
            end
            local travel = (c and c.neutral and not plan.neutral) and limits.travel or 0
            if c and c.capital <= room
                and plan.minutes + c.minutes + travel <= (limits.minutes or math.huge) then
                plan.actions[#plan.actions + 1] = c
                plan.profit = plan.profit + c.profit
                plan.risk = plan.risk + c.risk
                plan.capital = plan.capital + c.capital
                plan.minutes = plan.minutes + c.minutes + travel
                plan.days = math.max(plan.days, c.days)
                plan.goldDays = math.max(plan.goldDays, c.goldDays)
                plan.neutral = plan.neutral or c.neutral
                buys[buyKey] = true
                if c.sink ~= "vendor" then
                    sells[sellKey] = true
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

--- Steps in the order you'd walk them: collect what the plan uses from your bank and mailbox;
--- at your faction AH post what you hold first (its sell clock starts), then buy everything
--- (flips and reagents), post what sells there and vendor what goes to a vendor; buy vendor
--- reagents; craft; post and vendor what you crafted; then at Blackwater post what you brought,
--- buy, post and vendor; back home, post what you bought there. `held` (Holdings.Merge) says
--- where held units are: bags first, then the mailbox, then the bank. A craft with a cooldown
--- that isn't ready yet waits for it (`readyAt`, from `now`); one cast more than once is
--- `recurring` (Run waits out the cooldown between casts).
local function layoutSteps(plan, held, now)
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
    local function sortedKeys(map)
        local keys = {}
        for k in pairs(map) do
            keys[#keys + 1] = k
        end
        table.sort(keys)
        return keys
    end

    -- Held units the plan uses that aren't in your bags: one Collect step per place.
    local need = {}
    each(function(c) return c.uses ~= nil end, function(c)
        for key, units in pairs(c.uses) do
            need[key] = (need[key] or 0) + units
        end
    end)
    local fetch = { bank = {}, mail = {} }
    for _, key in ipairs(sortedKeys(need)) do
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
    local collectFor = {} -- key -> collect step indices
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
    local function buy(c)
        buyStep[c] = add({ type = "buy", where = c.src, action = c, key = c.key, itemId = c.itemId, qty = c.qty,
            price = c.maxBuy, avgBuy = c.avgBuy, gold = -c.cost, risk = c.riskInfo })
    end
    local function sell(c)
        local depends
        if c.kind == "craft" then
            depends = { craftStep[c] }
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
    local function atOwn(c)
        return c.src == "own" or ((isCraft(c) or isHeld(c)) and c.sink == "own")
    end

    -- Step 1 takes you to your faction's AH when the plan starts there (a trip step like the
    -- Blackwater one: it finishes when you open an auctioneer there).
    local reagentBuys = {}
    each(isCraft, function(c)
        for _, g in ipairs(c.reagents) do
            if g.ah > 0 then
                reagentBuys[#reagentBuys + 1] = true
            end
        end
    end)
    for _, c in ipairs(plan.actions) do
        if atOwn(c) or #reagentBuys > 0 or (c.learn and not c.learn.trainer) then
            add({ type = "travel", where = "own", start = true, gold = 0 })
            break
        end
    end
    -- Start clocks first: what you hold is posted before anything is bought. Bought items
    -- arrive by mail on Forever, so their posts come after all the buys (one mailbox trip).
    each(function(c) return isHeld(c) and c.sink == "own" end, sell)
    each(function(c) return c.src == "own" end, buy)
    -- Recipes to learn (2d part 2): bought with the rest, learned once out of the mailbox.
    local recipeBuy = {}
    each(function(c) return c.learn ~= nil and not c.learn.trainer end, function(c)
        local l = c.learn
        recipeBuy[c] = add({ type = "buy", where = "own", key = l.key, itemId = l.itemId, qty = 1, price = l.maxBuy,
            avgBuy = l.price, gold = -l.price, teaches = l.spellId, level = l.level, perDay = l.perDay,
            payback = l.payback, risk = c.riskInfo })
    end)
    -- Reagents for every craft, one buy step per item at the strictest max price.
    local merged, order = {}, {}
    each(isCraft, function(c)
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
        end
    end)
    local reagentStep = {}
    for _, m in ipairs(order) do
        reagentStep[m.key] = add({ type = "buy", where = "own", key = m.key, itemId = m.itemId, qty = m.qty,
            price = m.maxBuy, avgBuy = m.cost / m.qty, gold = -m.cost, reagent = true, risk = m.risk })
    end
    each(function(c) return c.src == "own" and c.sink ~= "neutral" end, sell)
    each(function(c) return isHeld(c) and c.sink == "vendor" end, sell)
    -- Vendor reagents (vials and the like), one step per item.
    local vendorItems, vendorOrder = {}, {}
    each(isCraft, function(c)
        for _, g in ipairs(c.reagents) do
            if g.vendor > 0 then
                local v = vendorItems[g.key]
                if not v then
                    v = { key = g.key, itemId = g.itemId, qty = 0, price = g.vendorBuy }
                    vendorItems[g.key] = v
                    vendorOrder[#vendorOrder + 1] = v
                end
                v.qty = v.qty + g.vendor
                if c.riskInfo and (not v.risk or (c.riskInfo.amount or 0) > (v.risk.amount or 0)) then
                    v.risk = c.riskInfo
                end
            end
        end
    end)
    local learnStep = {}
    each(function(c) return c.learn ~= nil end, function(c)
        if c.learn.trainer then
            learnStep[c] = add(Plans.TrainStep(c))
        else
            learnStep[c] = add({ type = "learn", where = "bags", key = c.learn.key, itemId = c.learn.itemId, qty = 1,
                spellId = c.learn.spellId, level = c.learn.level, gold = 0, depends = { recipeBuy[c] } })
        end
    end)
    local vendorStep = {}
    for _, v in ipairs(vendorOrder) do
        vendorStep[v.key] = add({ type = "vendorbuy", where = "vendor", key = v.key, itemId = v.itemId, qty = v.qty,
            price = v.price, gold = -v.qty * v.price, risk = v.risk })
    end
    each(isCraft, function(c)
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
        craftStep[c] = add({ type = "craft", where = "any", action = c, key = c.key, itemId = c.itemId,
            spellId = c.spellId, qty = c.crafts, perCraft = c.perCraft, makes = c.qty, cooldown = c.cooldown,
            recurring = (c.cooldown and c.crafts > 1) or nil, readyAt = c.readyIn and (now or 0) + c.readyIn or nil,
            reagents = reagents, gold = 0, depends = deps, risk = c.riskInfo })
    end)
    each(function(c) return isCraft(c) and c.sink ~= "neutral" end, sell)
    if plan.neutral then
        add({ type = "travel", where = "neutral", gold = 0 })
        each(function(c) return c.src == "neutral" end, buy)
        each(function(c) return c.sink == "neutral" end, sell)
        each(function(c) return c.src == "neutral" and c.sink == "vendor" end, sell)
        local back = false
        for _, c in ipairs(plan.actions) do
            if c.src == "neutral" and c.sink == "own" then
                back = true
            end
        end
        if back then
            add({ type = "travel", where = "own", gold = 0 })
            each(function(c) return c.src == "neutral" and c.sink == "own" end, sell)
        end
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
local function emptyReason(env)
    if env.gold <= 0 then
        return "No gold on this character to invest"
    elseif env.learning then
        return string.format("Nothing yet: sale data is still learning (%d of %d days)", env.historyDays, env.learningDays)
    end
    return "Nothing in the current data fits this plan"
end

--- Up to three strengths, best fit for the plan first, and the one main risk.
local function describe(kind, plan, env)
    local money = ns.DataFile.FormatMoneyShort
    if #plan.actions == 0 then
        return {}, emptyReason(env)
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
        lowrisk = { "safe", "held", "cheap", "spread", "fast", "margin", "craft", "quick", "rate" },
        perhour = { "rate", "quick", "fast", "craft", "margin", "held", "safe", "cheap", "spread" },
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
            return strengths, string.format("Can't make %s profit with your gold and today's listings",
                money(env.goldTarget))
        end
        return strengths, string.format("%s after risk, short of your %s goal (your gold and today's listings)",
            money(net), money(env.goldTarget))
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
    if #why == 0 then
        why[1] = "steady prices and regular sales"
    end
    return { level = level, amount = amount, why = why }
end

--- A Train step: learn a recipe at its profession's trainer, paying there (bought and learned in
--- one step, per the spec).
function Plans.TrainStep(c)
    local l = c.learn
    return { type = "train", where = "trainer", key = c.key, itemId = c.itemId, qty = 1, spellId = l.spellId,
        skillLine = l.skillLine, level = l.level, price = l.price, perDay = l.perDay, payback = l.payback,
        gold = -l.price, risk = c.riskInfo }
end

--- The Investments plan's steps: train what trainers teach (one stop each), then go to your AH,
--- buy each recipe there, and learn each once it's out of the mailbox. Crafting with them is
--- left to the other plans, which use what you know.
local function investSteps(plan)
    local steps = {}
    local function add(step)
        steps[#steps + 1] = step
        step.index = #steps
        return step.index
    end
    local fromAH = {}
    for _, c in ipairs(plan.actions) do
        if c.learn.trainer then
            add(Plans.TrainStep(c))
        else
            fromAH[#fromAH + 1] = c
        end
    end
    if #fromAH == 0 then
        return steps
    end
    add({ type = "travel", where = "own", start = true, gold = 0 })
    local buys = {}
    for i, c in ipairs(fromAH) do
        local l = c.learn
        buys[i] = add({ type = "buy", where = "own", key = l.key, itemId = l.itemId, qty = 1, price = l.maxBuy,
            avgBuy = l.price, gold = -l.price, teaches = l.spellId, level = l.level, perDay = l.perDay,
            payback = l.payback, risk = c.riskInfo })
    end
    for i, c in ipairs(fromAH) do
        add({ type = "learn", where = "bags", key = c.learn.key, itemId = c.learn.itemId, qty = 1,
            spellId = c.learn.spellId, level = c.learn.level, perDay = c.learn.perDay, payback = c.learn.payback,
            gold = 0, depends = { buys[i] } })
    end
    return steps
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
        plan.steps = investSteps(plan)
        plan.riskLevel = riskLevel(plan)
        plan.strengths, plan.mainRisk = describeInvest(plan, env)
        return plan
    end
    plan.steps = layoutSteps(plan, env.held, env.now)
    plan.riskLevel = riskLevel(plan)
    plan.strengths, plan.mainRisk = describe(kind, plan, env)
    for k, v in pairs(extra or {}) do
        plan[k] = v
    end
    return plan
end

--- Build all four plans.
--- env = { data, own, neutral (house tables), gold, goldTarget, windowDays, maxCapital,
---         sessionMinutes, travelMinutes, historyDays, learningDays, learning, stale,
---         skip = { ["key@own|neutral"] = true } (buys not to plan),
---         held (Holdings.Merge), reserve ({ [key] = units the followed plan sells already}),
---         known ({ [spellId] = true }), ready ({ [spellId] = false }: on cooldown, wait unknown),
---         readyAt ({ [spellId] = time } while on cooldown), now }
--- goldTarget is profit to make, not a balance to reach.
--- Copper throughout; maxCapital 0 means "no cap" (the low-risk plan then uses a quarter of
--- your gold).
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
            cache[days] = { ctx = ctx, list = list }
        end
        return cache[days].ctx, cache[days].list
    end
    local gold = env.gold
    local plans = {}
    local travel = env.travelMinutes or Plans.TRAVEL_MINUTES
    local function limits(t)
        t.travel = travel
        return t
    end

    -- Quickest X gold: the shortest selling window whose plan reaches the target (expected
    -- profit after risk), within the gold you have. Within a window, fastest money first.
    local quickest
    for _, days in ipairs(Plans.QUICKEST_WINDOWS) do
        local ctx, list = candidatesFor(days)
        local plan = pick(ctx, list, function(c)
            return adjusted(c) / (math.max(c.goldDays, Plans.QUICKEST_MIN_DAYS) + c.minutes / 1440 + 0.05)
        end, limits({ capital = gold, target = env.goldTarget }))
        quickest = plan
        if plan.profit - plan.risk >= env.goldTarget then
            plan.reached = true
            break
        end
    end
    plans.quickest = finish("quickest", quickest, env, { target = env.goldTarget })

    -- Most gold by X time: most profit per gold invested over the window, within your gold.
    -- It may also learn a recipe from the AH whose crafts pay it back within the window (2d part 2).
    local ctx, list = candidatesFor(env.windowDays)
    local withLearning = {}
    for _, c in ipairs(list) do
        withLearning[#withLearning + 1] = c
    end
    for _, c in ipairs(Candidates.Learning(ctx)) do
        withLearning[#withLearning + 1] = c
    end
    plans.most = finish("most", pick(ctx, withLearning, function(c)
        return adjusted(c) / math.max(c.capital, 1)
    end, limits({ capital = gold })), env, { windowDays = env.windowDays })

    -- Low risk / low capital: vendor sales and steady, fast-selling items only; risk counts double.
    ctx, list = candidatesFor(Plans.SHORT_DAYS)
    local L = Plans.LOWRISK
    local safe = {}
    for _, c in ipairs(list) do
        if c.sink == "vendor" or (c.sellThru >= L.minSellThru and c.vol <= L.maxVol and c.conf >= L.minConf) then
            safe[#safe + 1] = c
        end
    end
    local cap = env.maxCapital > 0 and math.min(env.maxCapital, gold) or math.floor(gold * L.capitalShare)
    plans.lowrisk = finish("lowrisk", pick(ctx, safe, function(c)
        return (c.profit - 2 * c.risk) / math.max(c.capital, 1)
    end, limits({ capital = cap })), env, { capitalCap = cap })

    -- Best gold per hour: profit per active minute, within the session length.
    plans.perhour = finish("perhour", pick(ctx, list, function(c)
        return adjusted(c) / math.max(c.minutes, 0.1)
    end, limits({ capital = gold, minutes = env.sessionMinutes })), env, { sessionMinutes = env.sessionMinutes })

    plans.invest = Plans.Investments(env)
    return plans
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
    table.sort(options, function(a, b)
        if a.learn.payback ~= b.learn.payback then
            return a.learn.payback < b.learn.payback
        end
        return a.spellId < b.spellId
    end)
    local plan = { actions = {}, profit = 0, risk = 0, capital = 0, minutes = 0, days = 0, goldDays = 0,
        neutral = false, perDay = 0, payback = 0 }
    for _, c in ipairs(options) do
        if #plan.actions < Plans.INVEST_MAX and plan.capital + c.learn.price <= env.gold then
            plan.actions[#plan.actions + 1] = c
            plan.capital = plan.capital + c.learn.price
            plan.perDay = plan.perDay + c.learn.perDay
            plan.profit = plan.profit + c.profit -- a week of crafting, less the recipe
            plan.risk = plan.risk + c.risk
            plan.minutes = plan.minutes + Candidates.BUY_MINUTES + Candidates.LEARN_MINUTES
        end
    end
    plan.payback = plan.perDay > 0 and plan.capital / plan.perDay or 0
    return finish("invest", plan, env, { paybackDays = limit })
end

return Plans
