-- Tests for Planner/Travel.lua (location-aware planning) and how plans use it: route shapes,
-- legs from Shortest Path Forever's estimates or the settings tab's round trip, recorded places.

return function(t)
    local GOLD = 10000

    -- Stormwind and Ironforge (your faction's), Gadgetzan (Blackwater). You stand next to
    -- Gadgetzan: 1 min there, 15 to Stormwind, 5 to Ironforge (a hearthstone, say).
    local function places()
        return {
            { id = "sw", side = "own", name = "Stormwind" },
            { id = "if", side = "own", name = "Ironforge" },
            { id = "gz", side = "neutral", name = "Gadgetzan" },
        }
    end
    local function travel(overrides)
        local tr = { source = "spf", places = places(), here = { sw = 15, ["if"] = 5, gz = 1 },
            between = { sw = { gz = 10 }, ["if"] = { gz = 12 }, gz = { sw = 10, ["if"] = 12 } } }
        for k, v in pairs(overrides or {}) do
            tr[k] = v
        end
        return tr
    end

    local flip = { kind = "flip", src = "own", sink = "own" }
    local toBlackwater = { kind = "flip", src = "own", sink = "neutral" }
    local fromBlackwater = { kind = "flip", src = "neutral", sink = "own" }
    local heldThere = { kind = "held", src = "held", sink = "neutral" }
    local heldVendor = { kind = "held", src = "held", sink = "vendor" }
    local craftBuys = { kind = "craft", src = "craft", sink = "neutral", reagents = { { ah = 3 } } }
    local craftHeld = { kind = "craft", src = "craft", sink = "neutral", reagents = { { ah = 0 } } }

    t.it("knows where each action buys and sells", function()
        local ns = t.fresh()
        local T = ns.Travel
        t.eq({ T.Sides(toBlackwater) }, { "own", "neutral" })
        t.eq({ T.Sides(heldThere) }, { nil, "neutral" })
        t.eq({ T.Sides(heldVendor) }, {})
        t.eq({ T.Sides(craftBuys) }, { "own", "neutral" }) -- reagents from your AH
        t.eq({ T.Sides(craftHeld) }, { nil, "neutral" })
        -- An arbitrage needs its buy before its sale.
        t.eq({ T.Assign({ "own", "neutral" }, toBlackwater) }, { 1, 2 })
        t.eq(T.Assign({ "own", "neutral" }, fromBlackwater), false)
        t.eq({ T.Assign({ "own", "neutral", "own" }, fromBlackwater) }, { 2, 3 })
        t.eq({ T.Assign({ "neutral", "own" }, heldThere) }, { nil, 1 })
        t.eq({ T.Assign({ "own" }, heldVendor) }, {})
    end)

    t.it("times a route by the quickest places, from where you stand", function()
        local ns = t.fresh()
        local env = { travel = travel(), travelMinutes = 8, neutral = true }
        -- Your AH then Blackwater: Ironforge 5 + 12 beats Stormwind 15 + 10.
        local r = ns.Travel.Route(env, { "own", "neutral" })
        t.eq(r.minutes, 17)
        t.eq({ r.stops[1].name, r.stops[2].name }, { "Ironforge", "Gadgetzan" })
        t.eq({ r.stops[1].minutes, r.stops[2].minutes, r.stops[2].estimated }, { 5, 12, true })
        -- Blackwater first, then home: 1 + 10 by Stormwind.
        r = ns.Travel.Route(env, { "neutral", "own" })
        t.eq({ r.minutes, r.stops[2].name }, { 11, "Stormwind" })
        t.eq(ns.Travel.Route(env, {}).minutes, 0)
    end)

    t.it("without estimates, charges the settings' round trip on the way to Blackwater only", function()
        local ns = t.fresh()
        local env = { travelMinutes = 8, neutral = true }
        local function minutes(sides)
            return ns.Travel.Route(env, sides).minutes
        end
        t.eq({ minutes({ "own" }), minutes({ "neutral" }), minutes({ "own", "neutral" }),
            minutes({ "neutral", "own" }), minutes({ "own", "neutral", "own" }) }, { 0, 8, 8, 8, 8 })
        local r = ns.Travel.Route(env, { "own", "neutral" })
        t.eq({ r.stops[1].estimated, r.stops[2].name }, { false, nil })
        -- A Blackwater AH not recorded yet: its legs fall back too; recorded ones are estimated.
        env.travel = travel({ places = { places()[1] } })
        r = ns.Travel.Route(env, { "own", "neutral" })
        t.eq({ r.stops[1].minutes, r.stops[1].estimated, r.stops[2].minutes, r.stops[2].estimated }, { 15, true, 8, false })
    end)

    t.it("drops visits a plan doesn't use and goes the quickest way its actions allow", function()
        local ns = t.fresh()
        local T = ns.Travel
        t.eq(T.Trim({ "own", "neutral", "own" }, { flip }), { "own" })
        t.eq(T.Trim({ "neutral", "own", "neutral" }, { toBlackwater }), { "own", "neutral" })
        t.eq(T.Trim({ "own" }, { heldVendor }), {})
        local env = { travel = travel(), travelMinutes = 8, neutral = true }
        -- Next to Gadgetzan: sell what you hold there first, then go home (1 + 10, not 15 + 10).
        local r = T.Cheapest(env, { flip, heldThere })
        t.eq({ r.sides, r.minutes }, { { "neutral", "own" }, 11 })
        -- An arbitrage to Blackwater must buy at home first: Ironforge, then Gadgetzan.
        r = T.Cheapest(env, { flip, toBlackwater })
        t.eq({ r.sides, r.minutes }, { { "own", "neutral" }, 17 })
        t.eq(T.Cheapest(env, { heldVendor }).minutes, 0)
        -- Without a Blackwater house, only your faction's AH.
        t.eq(#T.Shapes({}), 1)
    end)

    t.it("records an auction house once, wherever in the city you stood", function()
        local ns = t.fresh()
        local saved = {}
        local p, new = ns.Travel.Record(saved, "ah", "Alliance", { map = 1453, x = 0.61, y = 0.70, name = "Stormwind" }, 100)
        t.eq({ new, p.name, #saved.ah }, { true, "Stormwind", 1 })
        p, new = ns.Travel.Record(saved, "ah", "Alliance", { map = 1453, x = 0.63, y = 0.71, name = "Stormwind" }, 200)
        t.eq({ new, #saved.ah, p.x, p.at }, { false, 1, 0.63, 200 })
        ns.Travel.Record(saved, "ah", "Blackwater", { map = 1446, x = 0.52, y = 0.28, name = "Gadgetzan" }, 300)
        ns.Travel.Record(saved, "ah", "Horde", { map = 1454, x = 0.54, y = 0.65, name = "Orgrimmar" }, 300)
        t.eq(ns.Travel.Record(saved, "ah", "Alliance", nil, 400), nil) -- no position: nothing
        -- An Alliance character plans with the Alliance and Blackwater ones.
        local list = ns.Travel.AuctionPlaces(saved, "Alliance")
        t.eq(#list, 2)
        t.eq({ list[1].id, list[1].side, list[2].id, list[2].side, list[2].name }, { "ah1", "own", "ah2", "neutral", "Gadgetzan" })
    end)

    --- The sample data with Mageweave sold only at Blackwater, and 40 of it in your bags.
    local function fixture(ns, data, overrides)
        data.houses["normal-alliance"].items["4338"] = nil
        data.houses["normal-blackwater"].items["4338"] = { 4500, 3000, 20, 10, 0.5, 0, 0.1, 0.8, 4000, 4300, 4500 }
        local e = {
            data = data, own = data.houses["normal-alliance"], neutral = data.houses["normal-blackwater"],
            gold = 100 * GOLD, goldTarget = 1 * GOLD, windowDays = 3, sessionMinutes = 60, historyDays = 9,
            learningDays = 3, travelMinutes = 8,
            held = ns.Holdings.Merge({ bags = { items = { ["4338"] = { n = 40, b = 0, c = 7 } } }, bank = { items = {} } }),
        }
        for k, v in pairs(overrides or {}) do
            e[k] = v
        end
        return e
    end

    local function travelSteps(plan)
        local list = {}
        for _, s in ipairs(plan.steps) do
            if s.type == "travel" then
                list[#list + 1] = string.format("%s %s %s%s", s.where, tostring(s.place), tostring(s.minutes),
                    s.start and " start" or (s.back and " back" or ""))
            end
        end
        return list
    end

    t.it("starts at Blackwater when it's nearer, and counts the real minutes", function()
        local ns, data = t.fresh()
        local twoPlaces = travel({ places = { places()[1], places()[3] } })
        local plans = ns.Plans.BuildAll(fixture(ns, data, { travel = twoPlaces }))
        -- Quickest sells your Mageweave at Gadgetzan, a minute away.
        t.eq(travelSteps(plans.quickest), { "neutral Gadgetzan 1 start" })
        -- Deadline also buys at home for Blackwater: Gadgetzan, Stormwind, Gadgetzan (1 + 10 + 10)
        -- beats Stormwind then Gadgetzan (15 + 10), and posts your Mageweave on the way.
        local most = plans.most
        t.eq(most.route.sides, { "neutral", "own", "neutral" })
        t.eq(travelSteps(most), { "neutral Gadgetzan 1 start", "own Stormwind 10", "neutral Gadgetzan 10 back" })
        local types = {}
        for _, s in ipairs(most.steps) do
            types[#types + 1] = s.type .. ":" .. (s.key or s.where)
        end
        t.eq(types, { "travel:neutral", "post:4338", "travel:own", "buy:13926", "buy:15226", "vendor:15226",
            "travel:neutral", "post:13926" })
        local play = 0
        for _, c in ipairs(most.actions) do
            play = play + c.minutes
        end
        t.near(most.minutes, play + 21, 1e-9)
        t.eq(most.neutral, true)
        -- Without estimates: your faction's AH first, the 8 min round trip, as before.
        local plain = ns.Plans.BuildAll(fixture(ns, data)).most
        t.eq(travelSteps(plain), { "own nil 0 start", "neutral nil 8" })
    end)

    t.it("leaves out a Blackwater trip that doesn't fit today's session", function()
        local ns, data = t.fresh()
        local far = travel({ places = { places()[1], places()[3] }, here = { sw = 0, gz = 70 },
            between = { sw = { gz = 70 }, gz = { sw = 70 } } })
        local most = ns.Plans.BuildAll(fixture(ns, data, { travel = far })).most
        t.eq(most.route.sides, { "own" })
        t.eq(most.neutral, false)
        for _, c in ipairs(most.actions) do
            t.truthy(c.src ~= "neutral" and c.sink ~= "neutral", c.key)
        end
    end)

    t.it("Replan puts carried posts after the new plan's trip to their house", function()
        local ns = t.fresh()
        local old = { steps = {
            { index = 1, type = "buy", where = "own", key = "999", itemId = 999, qty = 3, status = "done", done = 3, depends = {} },
            { index = 2, type = "post", where = "own", key = "999", itemId = 999, qty = 3, status = "todo", done = 0,
                depends = { 1 } },
        } }
        local plan = { kind = "most", title = "Most", steps = {
            { type = "travel", where = "neutral", start = true, place = "Gadgetzan", minutes = 1, estimated = true },
            { type = "post", where = "neutral", key = "4338", itemId = 4338, qty = 5 },
            { type = "travel", where = "own", place = "Stormwind", minutes = 10, estimated = true },
            { type = "buy", where = "own", key = "13926", itemId = 13926, qty = 1 },
        } }
        local run, carried = ns.Run.Replan(old, plan, 0)
        t.eq(carried, 1)
        local list = {}
        for _, s in ipairs(run.steps) do
            list[#list + 1] = s.type .. ":" .. (s.key or s.where)
        end
        t.eq(list, { "travel:neutral", "post:4338", "travel:own", "post:999", "buy:13926" })
        t.eq({ run.steps[1].place, run.steps[1].minutes, run.steps[1].estimated }, { "Gadgetzan", 1, true })
    end)
end
