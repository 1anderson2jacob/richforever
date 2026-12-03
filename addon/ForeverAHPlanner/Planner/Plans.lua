-- The four plans (docs/spec.md, "How each plan chooses"): each is a greedy knapsack over the
-- candidate actions under the plan's own score and limits, then laid out as ordered steps.
-- Pure Lua 5.1 (no WoW API).

local _, ns = ...
ns = ns or {}

local Plans = {}
ns.Plans = Plans

Plans.ORDER = { "quickest", "most", "lowrisk", "perhour" }
Plans.TITLES = {
    quickest = "Quickest gold",
    most = "Most gold by deadline",
    lowrisk = "Low risk, low capital",
    perhour = "Best gold per hour",
}

Plans.MAX_ACTIONS = 20
-- Default round trip to a Blackwater AH (about 8 min from Stormwind to Booty Bay and back, per the user). It
-- depends on where you are and which neutral AH is closest, so env.travelMinutes overrides it
-- (/fahp set travel).
Plans.TRAVEL_MINUTES = 8
Plans.QUICKEST_WINDOWS = { 1, 2, 3, 5, 7 } -- days tried, shortest first
Plans.SHORT_DAYS = 2 -- selling window for the low-risk and per-hour plans
Plans.LOWRISK = { minSellThru = 0.5, maxVol = 0.15, minConf = 0.3, capitalShare = 0.25 }

local function adjusted(c)
    return c.profit - c.risk
end

--- Greedy knapsack: take candidates in score order while they fit. A candidate that doesn't
--- fit the remaining capital is shrunk to what does. One action per item and source house
--- (they would buy the same listings) and per item and sink house (they would compete for the
--- same buyers).
local function pick(ctx, cands, score, limits)
    local Candidates = ns.Candidates
    local order = {}
    for i, c in ipairs(cands) do
        order[i] = { c = c, s = score(c) }
    end
    table.sort(order, function(a, b)
        if a.s ~= b.s then
            return a.s > b.s
        end
        return a.c.key < b.c.key
    end)

    local plan = { actions = {}, profit = 0, risk = 0, capital = 0, minutes = 0, days = 0, neutral = false }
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
        if not buys[buyKey] and (c.sink == "vendor" or not sells[sellKey]) then
            local room = (limits.capital or math.huge) - plan.capital
            if c.capital > room and room > 0 then
                local perUnit = c.capital / c.qty
                c = Candidates.Evaluate(ctx, c.key, c.src, c.sink, math.floor(room / perUnit))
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
                plan.neutral = plan.neutral or c.neutral
                buys[buyKey] = true
                if c.sink ~= "vendor" then
                    sells[sellKey] = true
                end
            end
        end
    end
    return plan
end

--- Steps in the order you'd walk them: at your faction AH buy everything, post what sells
--- there and vendor what goes to a vendor; then at Blackwater post what you brought, buy, post
--- and vendor; back home, post what you bought at Blackwater.
local function layoutSteps(plan)
    local steps = {}
    local function add(step)
        steps[#steps + 1] = step
        step.index = #steps
        return step.index
    end
    local buyStep = {}
    local function buy(c)
        buyStep[c] = add({ type = "buy", where = c.src, action = c, key = c.key, itemId = c.itemId, qty = c.qty,
            price = c.maxBuy, avgBuy = c.avgBuy, gold = -c.cost, risk = c.riskInfo })
    end
    local function sell(c)
        if c.sink == "vendor" then
            add({ type = "vendor", where = c.src, action = c, key = c.key, itemId = c.itemId, qty = c.qty,
                price = c.vendorSell, gold = c.revenue, depends = { buyStep[c] }, risk = c.riskInfo })
        else
            add({ type = "post", where = c.sink, action = c, key = c.key, itemId = c.itemId, qty = c.qty,
                price = c.sellPrice, minPrice = c.minSell, value = c.value, hours = c.postHours,
                gold = c.profit + c.cost,
                depends = { buyStep[c] }, risk = c.riskInfo })
        end
    end
    local function each(filter, fn)
        for _, c in ipairs(plan.actions) do
            if filter(c) then
                fn(c)
            end
        end
    end
    -- Step 1 takes you to your faction's AH when the plan starts there (a trip step like the
    -- Blackwater one: it finishes when you open an auctioneer there).
    for _, c in ipairs(plan.actions) do
        if c.src == "own" then
            add({ type = "travel", where = "own", start = true, gold = 0 })
            break
        end
    end
    -- Buys come first (posts depend on them); posts right after, so sell clocks start early.
    each(function(c) return c.src == "own" end, buy)
    each(function(c) return c.src == "own" and c.sink ~= "neutral" end, sell)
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
        if c.kind ~= "vendor" then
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
    local vendorProfit = 0
    for _, c in ipairs(plan.actions) do
        if c.kind == "vendor" then
            vendorProfit = vendorProfit + c.profit
        end
    end
    if plan.days <= 1 then
        facts[#facts + 1] = { "fast", "Sells within about " .. hoursText(math.max(plan.days, 0.25)) }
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
        quickest = { "fast", "quick", "margin", "cheap", "safe", "spread", "rate" },
        most = { "margin", "spread", "safe", "fast", "rate", "cheap", "quick" },
        lowrisk = { "safe", "cheap", "spread", "fast", "margin", "quick", "rate" },
        perhour = { "rate", "quick", "fast", "margin", "safe", "cheap", "spread" },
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
        if c.kind ~= "vendor" then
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

local function finish(kind, plan, env, extra)
    plan.kind = kind
    plan.title = Plans.TITLES[kind]
    for _, c in ipairs(plan.actions) do
        c.riskInfo = Plans.ActionRisk(c, env)
    end
    plan.steps = layoutSteps(plan)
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
---         skip = { ["key@own|neutral"] = true } (buys not to plan) }
--- goldTarget is profit to make, not a balance to reach.
--- Copper throughout; maxCapital 0 means "no cap" (the low-risk plan then uses a quarter of
--- your gold).
function Plans.BuildAll(env)
    local Candidates = ns.Candidates
    local cache, shortlist = {}, nil
    local skip = env.skip or {}
    local function candidatesFor(days)
        if not cache[days] then
            local ctx = Candidates.Context(env.data, env.own, env.neutral, days)
            shortlist = shortlist or Candidates.Shortlist(ctx) -- the same for every window
            -- Buys you skipped ("key@house") stay out until newer data (Core.lua decides).
            local list = {}
            for _, c in ipairs(Candidates.Generate(ctx, shortlist)) do
                if not skip[c.key .. "@" .. c.src] then
                    list[#list + 1] = c
                end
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
            return adjusted(c) / (c.days + c.minutes / 1440 + 0.05)
        end, limits({ capital = gold, target = env.goldTarget }))
        quickest = plan
        if plan.profit - plan.risk >= env.goldTarget then
            plan.reached = true
            break
        end
    end
    plans.quickest = finish("quickest", quickest, env, { target = env.goldTarget })

    -- Most gold by X time: most profit per gold invested over the window, within your gold.
    local ctx, list = candidatesFor(env.windowDays)
    plans.most = finish("most", pick(ctx, list, function(c)
        return adjusted(c) / math.max(c.capital, 1)
    end, limits({ capital = gold })), env, { windowDays = env.windowDays })

    -- Low risk / low capital: vendor sales and steady, fast-selling items only; risk counts double.
    ctx, list = candidatesFor(Plans.SHORT_DAYS)
    local L = Plans.LOWRISK
    local safe = {}
    for _, c in ipairs(list) do
        if c.kind == "vendor" or (c.sellThru >= L.minSellThru and c.vol <= L.maxVol and c.conf >= L.minConf) then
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

    return plans
end

return Plans
