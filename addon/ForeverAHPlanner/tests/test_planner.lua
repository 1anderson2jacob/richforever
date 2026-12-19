-- Tests for Planner/Candidates.lua and Planner/Plans.lua against the sample data file.
-- Expected numbers are worked by hand from tests/fixtures (see the comments).

return function(t)
    local GOLD = 10000 -- copper per gold

    local function context(ns, data, days)
        return ns.Candidates.Context(data, data.houses["normal-alliance"], data.houses["normal-blackwater"], days)
    end

    local function find(list, key, src, sink)
        for _, c in ipairs(list) do
            if c.key == key and c.src == src and c.sink == sink then
                return c
            end
        end
    end

    local function env(_, data, overrides)
        local e = {
            data = data, own = data.houses["normal-alliance"], neutral = data.houses["normal-blackwater"],
            gold = 100 * GOLD, goldTarget = 1 * GOLD, windowDays = 3, maxCapital = 0, sessionMinutes = 60,
            historyDays = 9, learningDays = 3, learning = false, stale = false,
        }
        for k, v in pairs(overrides or {}) do
            e[k] = v
        end
        return e
    end

    t.it("finds a flip where the floor sits well below market value", function()
        local ns, data = t.fresh()
        -- Mageweave: mv 1500, min 600, p10 1300, p25 1450, 400 listed, 120 sold/day, sell-through 0.6.
        -- 3 days: cap 90 (1.5 days to sell: 24 h posts, 3 in the window); sale at 0.9 x mv = 1350
        -- sells with p 0.936; deposit 50 (20% of the 250 vendor price); an unsold unit is kept at
        -- 0.936 x 1500 x 0.95 - price risk 82.7 = 1251.1 (7 Dec 2026; it was the 250 vendor price);
        -- net/unit 1200.4 + 0.064 x 1251.1 - 31.2 = 1249.3, minus risk 133.2, over 1.1 -> buy up
        -- to 1014 -> 23 units (1014 is 23.7 units up the 600 -> 1300 slope).
        local c = ns.Candidates.Evaluate(context(ns, data, 3), "4338", "own", "own")
        t.eq(c.kind, "flip")
        t.eq(c.maxBuy, 1014)
        t.eq(c.qty, 23)
        t.eq(c.cost, 18429) -- (600 + 1002.5) / 2 x 23, rounded up
        t.eq(c.sellPrice, 1350)
        -- 23 sell in 0.38 days: risk 41.8 + 50.5 a unit; net 1200.4 + 0.064 x 1292 - 31.2 = 1251.9;
        -- revenue 23 x (1251.9 + 31.2) = 29511, less 717 of lost deposits and the cost.
        t.near(c.profit, 29511 - 717 - 18429, 2)
        t.near(c.risk, 2123, 2)
        t.eq(c.capital, 18429 + 23 * 50) -- plus one deposit per unit
        t.eq(c.neutral, false)
    end)

    t.it("posts fast sellers for 8 h, at a quarter of the deposit", function()
        local ns, data = t.fresh()
        local ctx = context(ns, data, 3)
        -- 20 Mageweave sell in 20 / (0.5 x 120) = 8 h: over 6 h, so 24 h and a 50c deposit.
        local c = ns.Candidates.Evaluate(ctx, "4338", "own", "own")
        t.eq({ c.postHours, c.deposit }, { 24, 50 })
        -- 10 sell in 4 h: 8 h, deposit 12c (5% of 250), so more profit per unit than at 24 h.
        local short = ns.Candidates.Evaluate(ctx, "4338", "own", "own", 10)
        t.eq({ short.postHours, short.deposit }, { 8, 12 })
        t.eq(short.capital, short.cost + 10 * 12)
        t.truthy(short.profit / short.qty > c.profit / c.qty)
        local plans = ns.Plans.BuildAll(env(ns, data))
        for _, step in ipairs(plans.most.steps) do
            if step.type == "post" then
                t.truthy(step.hours == 8 or step.hours == 24, "post steps carry their duration")
            end
        end
    end)

    t.it("buys listings below the vendor price to sell to a vendor", function()
        local ns, data = t.fresh()
        -- A green: one listed at 1500, vendor pays 3000. Too slow to flip on the AH.
        local list = ns.Candidates.Generate(context(ns, data, 3))
        local c = find(list, "15226", "own", "vendor")
        t.eq(c.kind, "vendor")
        t.eq({ c.qty, c.cost, c.profit, c.risk, c.days }, { 1, 1500, 1500, 0, 0 })
        t.eq(find(list, "15226", "own", "own"), nil)
    end)

    t.it("the minimum profit per step holds with every unit bought at the max price", function()
        local ns, data = t.fresh()
        -- The green a vendor buys at 3000: 2% back would allow 2941, but one unit bought at that
        -- makes 59c. The step must make 5s even then: at most 2500.
        local c = find(ns.Candidates.Generate(context(ns, data, 3)), "15226", "own", "vendor")
        t.eq({ c.qty, c.maxBuy }, { 1, 2500 })
        -- Mageweave flips: the higher the minimum, the fewer units, and at the max price the
        -- step still makes it.
        local function flip(m)
            local ctx = ns.Candidates.Context(data, data.houses["normal-alliance"], data.houses["normal-blackwater"], 3,
                { minProfit = m })
            return ns.Candidates.Evaluate(ctx, "4338", "own", "own")
        end
        local prev = math.huge
        for _, m in ipairs({ 0, 500, 2000, 3000 }) do
            local f = flip(m)
            t.truthy(f, "a flip at a minimum of " .. m)
            local worst = f.revenue - f.depositLoss - f.risk - f.qty * f.maxBuy
            t.truthy(worst >= m, "at the max price: " .. worst .. " >= " .. m)
            t.truthy(f.qty <= prev)
            prev = f.qty
        end
        -- Planned at 82s after risk, but that leans on the 6s listings: with every unit at the
        -- last one's price no quantity makes 40s (about 38s at best), so no flip.
        t.eq(flip(4000), nil)
    end)

    t.it("Related: what a step needs and what needs it, not through trips and Level steps", function()
        local ns = t.fresh()
        local steps = {
            { type = "travel" },                     -- 1
            { type = "buy", depends = { 1 } },       -- 2 reagent, shared by both crafts
            { type = "buy", depends = { 1 } },       -- 3 recipe
            { type = "learn", depends = { 3 } },     -- 4
            { type = "craft", depends = { 2, 4 } },  -- 5
            { type = "post", depends = { 5 } },      -- 6
            { type = "craft", depends = { 2 } },     -- 7 another craft from the same reagent
            { type = "post", depends = { 7 } },      -- 8
            { type = "level", depends = { 4 } },     -- 9 leveling after the Learn
            { type = "learn", depends = { 9 } },     -- 10 the next Learn, after leveling
        }
        for i, s in ipairs(steps) do
            s.index = i
        end
        local function set(list)
            local out = {}
            for _, i in ipairs(list) do
                out[i] = true
            end
            return out
        end
        -- The post: its craft, the craft's reagent and Learn, the recipe's buy, the trip; not the
        -- other craft from the same reagent.
        t.eq(ns.Plans.Related(steps, 6), set({ 1, 2, 3, 4, 5 }))
        -- The reagent buy: the trip, both crafts and their posts.
        t.eq(ns.Plans.Related(steps, 2), set({ 1, 5, 6, 7, 8 }))
        -- The Learn: through to the post, and the Level step after it but not past it.
        t.eq(ns.Plans.Related(steps, 4), set({ 1, 3, 5, 6, 9 }))
        -- A trip, clicked: what needs it directly, and on from those.
        t.eq(ns.Plans.Related(steps, 1)[8], true)
        t.eq(ns.Plans.Related(steps, 10), set({ 9 }))
    end)

    t.it("UnitsAtWorst: the most units whose max price leaves the minimum profit", function()
        local ns = t.fresh()
        local depth = { { 0, 100 }, { 100, 200 } }
        local W = ns.Candidates.UnitsAtWorst
        -- Each unit nets 250; listings rise from 100 to 200.
        t.eq({ W(depth, 100, 250, 1000, 0) }, { 100, 250 })
        t.eq({ W(depth, 100, 250, 1000, 5000) }, { 100, 200 }, "100 x (250 - 200) = 5000")
        -- 5500 can't be made with all 100 (the last at 200); 86 at up to 186 make 5504.
        t.eq({ W(depth, 100, 250, 1000, 5500) }, { 86, 186 })
        t.eq(W(depth, 100, 250, 1000, 7000), 0, "no quantity makes 70s")
        t.eq({ W(depth, 60, 250, 170, 500) }, { 60, 170 }, "the per-unit limit holds too")
    end)

    t.it("finds cross-faction arbitrage after both cuts", function()
        local ns, data = t.fresh()
        -- Golden Pearl: 28000 here, Blackwater lowest 55000 (cut 15%, 2 sold/day) -> 1 unit. It
        -- sells within 3 days with p 0.875 (3 24 h posts at sell-through 0.5); unsold it's kept at
        -- 0.875 x 60000 x 0.85 - price risk 2750 = 41875: net 40905.5 + 0.125 x 41875 - 262.5 =
        -- 45877, revenue 46139, less 262 of deposits and the 28125 cost.
        local list = ns.Candidates.Generate(context(ns, data, 3))
        local c = find(list, "13926", "own", "neutral")
        t.eq(c.kind, "arbitrage")
        t.eq(c.qty, 1)
        t.eq(c.sellPrice, 54999)
        t.eq(c.cost, 28125)
        t.eq(c.maxBuy, 30000) -- capped at this house's market value
        t.near(c.profit, 17752, 2)
        t.eq(c.neutral, true)
        -- Nothing else in the sample clears the margins after cuts: Arcanite, Thorium and Linen
        -- are listed too close to their market value, and Coal's 2g "market" is a troll
        -- listing (its 3-day median is 11s), so Blackwater coal at 9s 50c is no bargain.
        t.eq(find(list, "3857", "neutral", "own"), nil)
        -- Gold Bar: 12s here with 700 sold a day, "2g 10s" on Blackwater with 7 listed. A gap
        -- that size against a busy market isn't real.
        t.eq(find(list, "3577", "own", "neutral"), nil)
        t.eq(#list, 3)
    end)

    t.it("shrinks a candidate to fit a budget", function()
        local ns, data = t.fresh()
        local c = ns.Candidates.Evaluate(context(ns, data, 3), "4338", "own", "own", 10)
        t.eq(c.qty, 10)
        t.eq(c.cost, 6875)
    end)

    t.it("builds all four plans with steps, figure captions and a main risk", function()
        local ns, data = t.fresh()
        local plans = ns.Plans.BuildAll(env(ns, data))
        for _, kind in ipairs(ns.Plans.ORDER) do
            local p = plans[kind]
            t.truthy(p and p.title, kind)
            if kind ~= "invest" and kind ~= "level" then
                t.truthy(next(p.notes) ~= nil, kind .. " captions")
            end
            t.truthy(type(p.mainRisk) == "string", kind .. " risk")
        end
        -- No profession read: nothing to invest in, and it says why.
        t.eq(#plans.invest.actions, 0)
        t.truthy(plans.invest.mainRisk:find("Open each profession window once"), plans.invest.mainRisk)
        local most = plans.most
        t.eq(#most.actions, 3)
        t.eq(most.mainRisk, "Needs a trip to the Blackwater auction house")
        local types = {}
        for _, s in ipairs(most.steps) do
            types[#types + 1] = s.type .. ":" .. (s.key or s.where)
        end
        -- Ranked by profit per gold, each action also costing a twentieth of your gold (its
        -- slot): the Golden Pearl's bigger profit now beats the small vendor sale.
        t.eq(types, { "travel:own", "buy:13926", "buy:4338", "buy:15226", "post:4338", "vendor:15226", "travel:neutral",
            "post:13926" })
        t.truthy(most.steps[1].start, "step 1 takes you to your faction's AH")
        t.eq(most.steps[5].depends, { 3 })
    end)

    t.it("Deadline fits today's session; no plan is cut at a number of actions", function()
        local ns, data = t.fresh()
        local most = ns.Plans.BuildAll(env(ns, data)).most
        t.eq(most.playMinutes, 60, "one 60 min session: you Replan next time")
        t.truthy(most.todayMinutes <= 60)
        -- Three minutes: the Blackwater trip (8 min) no longer fits, nor does much else.
        local tight = ns.Plans.BuildAll(env(ns, data, { sessionMinutes = 3 })).most
        t.eq(tight.playMinutes, 3)
        t.truthy(tight.todayMinutes <= 3, tight.todayMinutes)
        t.truthy(#tight.actions >= 1 and #tight.actions < #most.actions, #tight.actions)
        for _, c in ipairs(tight.actions) do
            t.truthy(c.sink ~= "neutral", c.key)
        end
        t.truthy(ns.Plans.MAX_ACTIONS >= 200, "only a guard against broken data")
    end)

    t.it("stops the quickest plan once the target is reached", function()
        local ns, data = t.fresh()
        local p = ns.Plans.BuildAll(env(ns, data, { goldTarget = 1000 })).quickest
        t.eq(p.reached, true)
        t.eq(#p.actions, 1)
        local far = ns.Plans.BuildAll(env(ns, data, { goldTarget = 1000 * GOLD })).quickest
        t.eq(far.reached, nil)
        local net = ns.DataFile.FormatMoneyShort(far.profit - far.risk)
        t.eq(far.mainRisk, net .. " after risk, short of your 1000g goal")
        t.eq(far.riskDetail, "Counting your gold and today's listings.")
    end)

    t.it("keeps every plan within the gold on hand", function()
        local ns, data = t.fresh()
        local plans = ns.Plans.BuildAll(env(ns, data, { gold = 10000 }))
        for _, kind in ipairs(ns.Plans.ORDER) do
            t.truthy(plans[kind].capital <= 10000, kind)
        end
        -- Vendor buy (1500) first, then Mageweave shrunk from 23 to 9 units to fit 8500 (at the
        -- full buy's average of 851 a unit, deposit included).
        local most = plans.most
        t.eq(#most.actions, 2)
        t.eq(most.actions[2].qty, 9)
        local none = ns.Plans.BuildAll(env(ns, data, { gold = 0 }))
        t.eq(#none.most.actions, 0)
        t.eq(none.most.riskLevel, "none")
        t.eq(none.most.notes, {})
        t.eq(none.most.mainRisk, "No gold on this character to invest")
    end)

    t.it("the settings tab's gold cap holds Quickest and Deadline to it", function()
        local ns, data = t.fresh()
        local capped = ns.Plans.BuildAll(env(ns, data, { capitalCap = 10000, goldTarget = 1000 * GOLD }))
        local poor = ns.Plans.BuildAll(env(ns, data, { gold = 10000, goldTarget = 1000 * GOLD }))
        for _, kind in ipairs({ "quickest", "most" }) do
            t.truthy(capped[kind].capital <= 10000, kind)
            t.eq(capped[kind].profit, poor[kind].profit, kind .. " plans as if it had only the cap")
        end
        local cappedSays = capped.quickest.mainRisk .. " " .. (capped.quickest.riskDetail or "")
        t.truthy(cappedSays:find("you'll tie up (settings)", 1, true), cappedSays)
        t.truthy((poor.quickest.mainRisk .. " " .. (poor.quickest.riskDetail or "")):find("your gold", 1, true))
        -- 0 (the default) and a cap above your gold change nothing.
        local free = ns.Plans.BuildAll(env(ns, data))
        for _, cap in ipairs({ 0, 1000 * GOLD }) do
            t.eq(ns.Plans.BuildAll(env(ns, data, { capitalCap = cap })).most.profit, free.most.profit)
        end
    end)

    t.it("without Blackwater, plans stay on your faction's AH", function()
        local ns, data = t.fresh()
        local with = ns.Plans.BuildAll(env(ns, data))
        local function trips(plan)
            local n = 0
            for _, s in ipairs(plan.steps) do
                if s.type == "travel" and s.where == "neutral" then
                    n = n + 1
                end
            end
            return n
        end
        t.truthy(trips(with.most) + trips(with.quickest) > 0, "the fixture's plans go to Blackwater")
        local without = ns.Plans.BuildAll(env(ns, data, { neutral = false }))
        for _, kind in ipairs({ "quickest", "most" }) do
            t.eq(trips(without[kind]), 0, kind)
            for _, c in ipairs(without[kind].actions) do
                t.truthy(c.src ~= "neutral" and c.sink ~= "neutral", kind .. " " .. c.key)
            end
        end
    end)

    t.it("reuses the item shortlist while the market data is the same", function()
        local ns, data = t.fresh()
        local scans = 0
        local scan = ns.Candidates.ScanShortlist
        ns.Candidates.ScanShortlist = function(ctx)
            scans = scans + 1
            return scan(ctx)
        end
        local first = ns.Plans.BuildAll(env(ns, data))
        local again = ns.Plans.BuildAll(env(ns, data, { gold = 50 * GOLD })) -- a Replan: other gold, same data
        t.eq(scans, 1, "scanned once")
        t.eq(#again.most.actions, #ns.Plans.BuildAll(env(ns, data, { gold = 50 * GOLD })).most.actions)
        t.eq(first.most.profit, ns.Plans.BuildAll(env(ns, data)).most.profit)
        -- A scan lays a new house table over the file's: scanned again.
        local scanned = { items = {}, cut = data.houses["normal-alliance"].cut }
        for k, v in pairs(data.houses["normal-alliance"].items) do
            scanned.items[k] = v
        end
        ns.Plans.BuildAll(env(ns, data, { own = scanned }))
        t.eq(scans, 2, "new market data: scanned again")
    end)

    t.it("a build sliced across frames gives the same plans as a direct one", function()
        local ns, data = t.fresh()
        local direct = ns.Plans.BuildAll(env(ns, data, { gold = 1000000, goldTarget = 10000 }))
        ns = t.fresh() -- a fresh shortlist, so the slices cover the item scan too
        ns.Market.PAUSE_EVERY = 1 -- read the "clock" at every pause
        local co = coroutine.create(function()
            return ns.Plans.BuildAll(env(ns, data, { gold = 1000000, goldTarget = 10000 }))
        end)
        local slices, sliced = 0
        repeat
            ns.slice = { co = co, over = function() return true end } -- every pause gives the frame back
            local ok
            ok, sliced = coroutine.resume(co)
            ns.slice = nil
            t.truthy(ok, tostring(sliced))
            slices = slices + 1
        until coroutine.status(co) == "dead"
        t.truthy(slices > 10, "it paused " .. slices .. " times")
        for _, kind in ipairs(ns.Plans.ORDER) do
            t.eq(#sliced[kind].steps, #direct[kind].steps, kind)
            t.eq({ sliced[kind].profit, sliced[kind].risk, sliced[kind].capital },
                { direct[kind].profit, direct[kind].risk, direct[kind].capital }, kind)
        end
        -- Outside a sliced build a pause does nothing.
        ns.slice = { co = co, over = function() return true end }
        ns.Market.Pause()
        ns.slice = nil
    end)

    t.it("counts the Blackwater trip time you set", function()
        local ns, data = t.fresh()
        local default = ns.Plans.BuildAll(env(ns, data)).most
        local near = ns.Plans.BuildAll(env(ns, data, { travelMinutes = 2 })).most -- e.g. next to Gadgetzan
        t.eq(default.neutral, true)
        t.near(default.minutes - near.minutes, 6, 1e-9) -- default 8 min
    end)

    --- The keys and sinks of a plan's actions, as "key>sink".
    local function picked(plan)
        local list = {}
        for _, c in ipairs(plan.actions) do
            list[#list + 1] = c.key .. ">" .. c.sink
        end
        return list
    end

    t.it("trusts the game client's vendor price over the data file's", function()
        local ns, data = t.fresh()
        local e = env(ns, data, { gold = 1000000, goldTarget = 10000 })
        t.eq(picked(ns.Plans.BuildAll(e).most), { "13926>neutral", "4338>own", "15226>vendor" })
        -- The client says a vendor pays 1s for the green, not the file's 30s (8 Dec 2026: Bottled
        -- Screams, 2g 50s in Blizzard's data, 50s in game): no buying it to vendor.
        local asked = {}
        e.vendorPrice = function(itemId)
            asked[#asked + 1] = itemId
            return itemId == 15226 and 100 or nil
        end
        t.eq(picked(ns.Plans.BuildAll(e).most), { "13926>neutral", "4338>own" })
        -- Not every item with a vendor price is asked about: only those that could be sold to one.
        local distinct, priced = {}, 0
        for _, id in ipairs(asked) do
            distinct[id] = true
        end
        local n = 0
        for _ in pairs(distinct) do
            n = n + 1
        end
        for _, st in pairs(data.static) do
            priced = priced + ((st.vendorSell or 0) > 0 and 1 or 0)
        end
        t.truthy(n > 0 and n < priced, string.format("asked about %d of %d priced items", n, priced))
    end)

    t.it("Max risk keeps each plan's steps at or below the level chosen for it", function()
        local ns, data = t.fresh()
        -- High (the default): the Mageweave flip (medium) and the Golden Pearl at Blackwater (high).
        local high = ns.Plans.BuildAll(env(ns, data, { gold = 1000000, goldTarget = 10000 }))
        t.eq(picked(high.most), { "13926>neutral", "4338>own", "15226>vendor" })
        t.eq({ high.most.riskCap, high.quickest.riskCap, high.invest.riskCap }, { "high", "high", nil })
        -- Medium on Deadline only: the pearl goes; Quickest keeps it.
        local e = env(ns, data, { gold = 1000000, goldTarget = 10000, riskCap = { quickest = "high", most = "medium" } })
        local mixed = ns.Plans.BuildAll(e)
        t.eq(picked(mixed.most), { "4338>own", "15226>vendor" })
        t.eq(mixed.most.riskCap, "medium")
        t.eq(picked(mixed.quickest), { "4338>own", "13926>neutral" })
        for _, c in ipairs(mixed.most.actions) do
            t.truthy(ns.Plans.WithinRisk(c, e, "medium"), c.key)
        end
        -- Low: only vendor sales here (Mageweave is medium); a goal missed says the cap.
        local low = ns.Plans.BuildAll(env(ns, data, { gold = 1000000, goldTarget = 10000,
            riskCap = { quickest = "low", most = "low" } }))
        t.eq(picked(low.most), { "15226>vendor" })
        t.truthy(low.quickest.riskDetail:find("at low risk or lower%.$"), low.quickest.riskDetail)
        -- The cap is the risk column's level and nothing else: a low-risk sale passes Low however
        -- its price swings (a steady-seller filter on Low dropped rows marked low; the user, 6 Dec 2026).
        local swings = { sink = "own", profit = 1000, risk = 50, sellThru = 0.2, vol = 0.4, conf = 0.1 }
        t.eq(ns.Plans.ActionRisk(swings, e).level, "low")
        t.truthy(ns.Plans.WithinRisk(swings, e, "low"))
        swings.risk = 150
        t.truthy(not ns.Plans.WithinRisk(swings, e, "low"), "15% of its profit: medium")
        t.truthy(ns.Plans.WithinRisk(swings, e, "medium"))
        -- While data is learning every level is "learning": the cap can't tell, so it holds nothing back.
        local learning = env(ns, data, { historyDays = 1, learning = true })
        t.truthy(ns.Plans.WithinRisk({ sink = "own", profit = 100, risk = 90 }, learning, "low"))
        t.truthy(not ns.Plans.WithinRisk({ sink = "own", profit = 100, risk = 90 }, e, "medium"))
    end)

    t.it("warns about learning data before anything else", function()
        local ns, data = t.fresh()
        local p = ns.Plans.BuildAll(env(ns, data, { learning = true, historyDays = 1 })).most
        t.eq(p.mainRisk, "Sale rates still learning (1 of 3 days of data)")
    end)

    t.it("formats short money amounts", function()
        local ns = t.fresh()
        t.eq(ns.DataFile.FormatMoneyShort(1234567), "123g 45s")
        t.eq(ns.DataFile.FormatMoneyShort(4567), "45s 67c")
        t.eq(ns.DataFile.FormatMoneyShort(-95), "-95c")
        t.eq(ns.DataFile.FormatMoneyShort(1000000), "100g")
        t.eq(ns.DataFile.FormatMoneyShort(2200), "22s")
    end)

    t.it("rates each action's risk from its share of the profit, with reasons", function()
        local ns = t.fresh()
        local R = ns.Plans.ActionRisk
        local e = { historyDays = 9, learningDays = 3 }
        t.eq(R({ sink = "vendor", risk = 0, profit = 500 }, e).level, "none")
        local steady = { sink = "own", risk = 50, profit = 1000, vol = 0.05, conf = 0.8, days = 1, soldPerDay = 40 }
        t.eq(R(steady, e), { level = "low", amount = 50, why = { "steady prices and regular sales" } })
        local shaky = { sink = "neutral", risk = 400, profit = 1000, vol = 0.32, conf = 0.1, days = 3.4,
            soldPerDay = 1 }
        t.eq(R(shaky, e), { level = "high", amount = 400, why = { "prices vary about 32% from day to day",
            "few sales seen", "thin Blackwater market", "slow to sell (about 3 days)",
            "a thin margin: the risk is 40% of a 10s profit" } })
        t.eq(R({ sink = "own", risk = 150, profit = 1000, vol = 0, conf = 0.9, days = 1 }, e).level, "medium")
        -- Steady but a thin margin (the Arcanite transmute, 7 Dec 2026): the reason says why it's high.
        t.eq(R({ sink = "own", risk = 356, profit = 980, vol = 0.04, conf = 0.78, days = 0.3, soldPerDay = 108 }, e).why,
            { "steady prices and regular sales", "but a thin margin: the risk is 36% of a 9s 80c profit" })
        -- Under 3 days of history every item reads alike: say so instead of a level.
        local learning = R(steady, { historyDays = 1, learningDays = 3 })
        t.eq(learning.level, "learning")
        t.eq(learning.why, { "1 of 3 days of history, so this mostly reflects too little data" })
    end)

    t.it("plan steps carry their action's risk, and a followed run keeps it", function()
        local ns, data = t.fresh()
        local plan = ns.Plans.BuildAll(env(ns, data)).most
        local seen = 0
        for _, st in ipairs(plan.steps) do
            if st.type ~= "travel" then
                t.truthy(st.risk and st.risk.level, "step " .. st.index .. " has a risk")
                seen = seen + 1
            end
        end
        t.truthy(seen > 0)
        local run = ns.Run.New(plan, 0)
        t.eq(run.steps[2].risk, plan.steps[2].risk)
        local young = ns.Plans.BuildAll(env(ns, data, { historyDays = 1 })).most
        for _, st in ipairs(young.steps) do
            if st.risk then
                -- Vendor sales have no AH risk at any age; everything else is "learning".
                t.eq(st.risk.level, st.type == "vendor" and "none" or (st.action.sink == "vendor" and "none")
                    or "learning", "step " .. st.index)
            end
        end
    end)
end
