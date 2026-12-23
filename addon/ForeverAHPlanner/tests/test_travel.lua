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

    -- Part B: vendor, trainer and bank steps placed where they're done.
    -- Stormwind's AH (map 1), its bank and Thread vendor nearby; Ironforge's AH (map 2) and a
    -- Flux vendor and Alchemy trainer there; Gadgetzan (map 3). Minutes by name.
    local MIN = {
        ["you>SW AH"] = 1, ["you>IF AH"] = 9, ["you>SW bank"] = 0.5, ["SW bank>SW AH"] = 0.5,
        ["SW AH>GZ AH"] = 10, ["SW AH>Gerrig"] = 8, ["SW AH>Thread"] = 1, ["SW AH>SW bank"] = 1,
        ["SW AH>Trainer"] = 8, ["Gerrig>SW AH"] = 8, ["Gerrig>IF AH"] = 1, ["Gerrig>GZ AH"] = 12,
        ["Trainer>IF AH"] = 1, ["Trainer>SW AH"] = 8,
    }
    local function partB(placesOverride)
        local ah = {
            { id = "ah1", side = "own", name = "SW AH", map = 1, x = 0.6, y = 0.7 },
            { id = "ah2", side = "own", name = "IF AH", map = 2, x = 0.2, y = 0.5 },
            { id = "ah3", side = "neutral", name = "GZ AH", map = 3, x = 0.5, y = 0.3 },
        }
        return {
            travel = { places = ah, here = {}, between = {}, estimate = function(from, to)
                return MIN[(from and from.name or "you") .. ">" .. to.name]
            end },
            places = placesOverride or {
                merchant = {
                    { npc = "Thread", name = "Thread", map = 1, x = 0.62, y = 0.7, items = { [2320] = 9 } },
                    { npc = "Gerrig", name = "Gerrig", map = 2, x = 0.3, y = 0.5, items = { [3466] = 1800 } },
                },
                trainer = { { npc = "Trainer", name = "Trainer", map = 2, x = 0.25, y = 0.5, skillLine = 171 } },
                bank = { { name = "SW bank", map = 1, x = 0.61, y = 0.68 } },
            },
        }
    end
    local function types(plan)
        local list = {}
        for _, s in ipairs(plan.steps) do
            list[#list + 1] = s.type .. ":" .. (s.where or "") .. (s.detour and "*" or "") .. (s.place and ("@" .. s.place) or "")
        end
        return list
    end

    t.it("gives a nearby vendor and bank their own trips", function()
        local ns = t.fresh()
        local plan = { minutes = 10, steps = {
            { index = 1, type = "collect", where = "bank", depends = {} },
            { index = 2, type = "travel", where = "own", start = true, placeId = "ah1", minutes = 1, depends = {} },
            { index = 3, type = "vendorbuy", where = "vendor", itemId = 2320, depends = {} },
            { index = 4, type = "craft", where = "any", depends = { 1, 3 } },
        } }
        ns.Travel.PlaceSteps(partB(), plan)
        -- The bank gets its own trip even this close (the user, 7 Dec 2026), and so does a vendor by
        -- the AH (11 Dec 2026: one half a city away was only named on its step).
        t.eq(types(plan), { "travel:bank*@SW bank", "collect:bank@SW bank", "travel:own", "travel:vendor*@Thread",
            "vendorbuy:vendor@Thread", "craft:any" })
        t.eq(plan.steps[5].npc, "Thread")
        t.eq(plan.steps[6].depends, { 2, 5 })
    end)

    t.it("adds a trip to a vendor further away, and one back to an AH after it", function()
        local ns = t.fresh()
        local plan = { minutes = 20, todayMinutes = 20, steps = {
            { index = 1, type = "travel", where = "own", start = true, placeId = "ah1", minutes = 1, depends = {} },
            { index = 2, type = "buy", where = "own", itemId = 2840, depends = {} },
            { index = 3, type = "vendorbuy", where = "vendor", itemId = 3466, depends = {} },
            { index = 4, type = "craft", where = "any", depends = { 2, 3 } },
            { index = 5, type = "post", where = "own", depends = { 4 } },
            { index = 6, type = "travel", where = "neutral", placeId = "ah3", minutes = 10, depends = {} },
            { index = 7, type = "post", where = "neutral", depends = { 4 } },
        } }
        ns.Travel.PlaceSteps(partB(), plan)
        -- Flux only from Gerrig in Ironforge: go there (8 min), craft, back to Ironforge's AH
        -- (1 min) to post, then Gadgetzan from there (its leg as before: from an AH).
        t.eq(types(plan), { "travel:own", "buy:own", "travel:vendor*@Gerrig", "vendorbuy:vendor@Gerrig",
            "craft:any", "travel:own@IF AH", "post:own", "travel:neutral", "post:neutral" })
        t.eq({ plan.steps[3].minutes, plan.steps[3].estimated, plan.steps[6].minutes, plan.steps[6].back },
            { 8, true, 1, true })
        -- Depends follow the steps: the craft waits for the buy and the vendor buy.
        t.eq(plan.steps[5].depends, { 2, 4 })
        t.eq(plan.steps[7].depends, { 5 })
        t.eq(plan.steps[9].depends, { 5 })
        for i, st in ipairs(plan.steps) do
            t.eq(st.index, i)
        end
        t.eq({ plan.minutes, plan.todayMinutes }, { 29, 29 })
    end)

    t.it("re-times the next AH trip from a detour", function()
        local ns = t.fresh()
        local plan = { minutes = 20, steps = {
            { index = 1, type = "travel", where = "own", start = true, placeId = "ah1", minutes = 1, depends = {} },
            { index = 2, type = "vendorbuy", where = "vendor", itemId = 3466, depends = {} },
            { index = 3, type = "travel", where = "neutral", placeId = "ah3", minutes = 10, depends = {} },
        } }
        ns.Travel.PlaceSteps(partB(), plan)
        t.eq(types(plan), { "travel:own", "travel:vendor*@Gerrig", "vendorbuy:vendor@Gerrig", "travel:neutral" })
        t.eq(plan.steps[4].minutes, 12) -- from Gerrig, not Stormwind
        t.eq(plan.minutes, 20 + 8 + 12 - 10)
    end)

    t.it("sends a Train step to the trainer of its profession", function()
        local ns = t.fresh()
        local plan = { minutes = 5, steps = {
            { index = 1, type = "travel", where = "own", start = true, minutes = 1, depends = {} },
            { index = 2, type = "train", where = "trainer", skillLine = 171, spellId = 7836, depends = {} },
            { index = 3, type = "level", where = "any", skillLine = 171, depends = { 2 } },
        } }
        ns.Travel.PlaceSteps(partB(), plan)
        -- A plan without a route (Leveling) starts at the nearest AH of its side.
        t.eq(types(plan), { "travel:own@SW AH", "travel:trainer*@Trainer", "train:trainer@Trainer", "level:any" })
        t.eq(plan.steps[4].depends, { 3 })
        -- A trainer by the AH still gets its trip (the user, 7 Dec 2026), then back to the AH.
        local env = partB({ trainer = { { npc = "Lily", name = "SW trainer", map = 1, x = 0.61, y = 0.7, skillLine = 171 } } })
        local near = { minutes = 5, steps = {
            { index = 1, type = "train", where = "trainer", skillLine = 171, depends = {} },
            { index = 2, type = "train", where = "trainer", skillLine = 171, depends = {} },
            { index = 3, type = "travel", where = "own", start = true, placeId = "ah1", minutes = 1, depends = {} },
            { index = 4, type = "buy", where = "own", depends = {} },
        } }
        MIN["you>SW trainer"], MIN["SW trainer>SW AH"] = 0.5, 0.5
        ns.Travel.PlaceSteps(env, near)
        -- Two recipes from her: one trip.
        t.eq(types(near), { "travel:trainer*@SW trainer", "train:trainer@SW trainer", "train:trainer@SW trainer",
            "travel:own", "buy:own" })
        t.eq({ near.steps[1].npc, near.steps[4].minutes }, { "Lily", 0.5 })
        -- Another profession's trainer isn't it; nothing recorded leaves the steps alone.
        local other = { minutes = 5, steps = {
            { index = 1, type = "train", where = "trainer", skillLine = 185, depends = {} } } }
        ns.Travel.PlaceSteps(partB(), other)
        -- Its trainer isn't recorded: an untimed trip to it, no place (the user, 7 Dec 2026).
        t.eq(types(other), { "travel:trainer*", "train:trainer" })
        t.eq({ other.steps[1].skillLine, other.steps[1].minutes, other.steps[1].place }, { 185, nil, nil })
        -- Then an AH trip is untimed (from somewhere unknown); two such Train steps share a trip.
        local two = { minutes = 5, steps = {
            { index = 1, type = "train", where = "trainer", skillLine = 185, depends = {} },
            { index = 2, type = "train", where = "trainer", skillLine = 185, depends = {} },
            { index = 3, type = "travel", where = "own", placeId = "ah1", minutes = 1, depends = {} },
        } }
        ns.Travel.PlaceSteps(partB(), two)
        t.eq(types(two), { "travel:trainer*", "train:trainer", "train:trainer", "travel:own" })
        t.eq(two.steps[4].minutes, nil)
        local plain = { minutes = 5, steps = {
            { index = 1, type = "travel", where = "own", start = true, depends = {} },
            { index = 2, type = "vendorbuy", where = "vendor", itemId = 3466, depends = {} } } }
        ns.Travel.PlaceSteps({ places = {} }, plain)
        t.eq(types(plain), { "travel:own", "vendorbuy:vendor" })
    end)

    t.it("records a merchant with its wares, once per NPC and place", function()
        local ns = t.fresh()
        local saved = {}
        local pos = { map = 1453, x = 0.6, y = 0.7, name = "Stormwind City" }
        local _, new = ns.Travel.Record(saved, "merchant", nil, pos, 1, { npc = "Gerrig", items = { [3466] = 1800 } })
        t.eq(new, true)
        _, new = ns.Travel.Record(saved, "merchant", nil, pos, 2, { npc = "Gerrig", items = { [3466] = 1800, [2320] = 9 } })
        t.eq({ new, #saved.merchant, saved.merchant[1].items[2320] }, { false, 1, 9 })
        -- Another merchant standing beside him is another place.
        _, new = ns.Travel.Record(saved, "merchant", nil, pos, 3, { npc = "Tharynn", items = {} })
        t.eq({ new, #saved.merchant }, { true, 2 })
    end)

    t.it("Deadline counts a trip to a far vendor while it chooses, and stays in the session", function()
        local ns, data = t.fresh()
        -- Peacebloom and Silverleaf held, Minor Healing Potion known; vials sold only by Gerrig,
        -- `leg` minutes from your AH (in Stormwind, map 1). 60 min session.
        local function deadline(leg)
            local held = ns.Holdings.Merge({ bags = { items = { ["2447"] = { n = 30, b = 0, c = 7 } } },
                bank = { items = { ["765"] = { n = 20, b = 0, c = 7 } } } })
            local e = {
                data = data, own = data.houses["normal-alliance"], gold = 100 * GOLD, goldTarget = GOLD,
                windowDays = 3, sessionMinutes = 60, historyDays = 9, learningDays = 3, travelMinutes = 8,
                held = held, known = { [2330] = true },
                travel = { places = { { id = "ah1", side = "own", name = "SW", map = 1, x = 0.5, y = 0.5 } },
                    here = { ah1 = 0 }, between = {}, estimate = function(from, to)
                        return ((from and from.map or 1) == to.map) and 0.5 or leg
                    end },
                places = { merchant = { { npc = "Gerrig", name = "IF", map = 2, x = 0.3, y = 0.3, items = { [3371] = 4 } } } },
            }
            local most = ns.Plans.BuildAll(e).most
            local crafts, trips = 0, {}
            for _, c in ipairs(most.actions) do
                crafts = crafts + (c.kind == "craft" and c.crafts or 0)
            end
            for _, st in ipairs(most.steps) do
                if st.type == "travel" then
                    trips[#trips + 1] = st.where .. " " .. tostring(st.minutes)
                end
            end
            return most, crafts, trips
        end
        -- 20 min each way still fits: there, back to the AH, all within the hour.
        local most, crafts, trips = deadline(20)
        t.eq({ crafts, trips }, { 60, { "own 0", "vendor 20", "own 20" } })
        t.truthy(most.minutes <= 60, "within the session: " .. most.minutes)
        t.near(most.minutes, most.todayMinutes, 1e-9)
        -- 25 each way leaves time for fewer potions; 40 for none, so the trip is left out too.
        most, crafts, trips = deadline(25)
        t.truthy(crafts > 0 and crafts < 60, crafts)
        t.eq(trips, { "own 0", "vendor 25", "own 25" })
        t.truthy(most.minutes <= 60, "within the session: " .. most.minutes)
        most, crafts, trips = deadline(40)
        t.eq({ crafts, trips }, { 0, { "own 0" } })
        t.truthy(most.minutes <= 60)
    end)

    t.it("collects at the bank on the way to the first AH, before going there", function()
        local ns = t.fresh()
        -- You're out in the world: Ironforge's bank 5 min away but 8 from Stormwind's AH;
        -- Stormwind's bank 9 away, 1 from its AH. On the way: Stormwind (10, not 13).
        local minutes = { ["you>IF bank"] = 5, ["you>SW bank"] = 9, ["IF bank>SW AH"] = 8, ["SW bank>SW AH"] = 1,
            ["you>SW AH"] = 10 }
        local env = {
            travel = { places = { { id = "ah1", side = "own", name = "SW AH", map = 1, x = 0.6, y = 0.7 } },
                estimate = function(from, to) return minutes[(from and from.name or "you") .. ">" .. to.name] end },
            places = { bank = { { name = "IF bank", map = 2, x = 0.3, y = 0.6 }, { name = "SW bank", map = 1, x = 0.62, y = 0.7 } } },
        }
        local plan = { minutes = 15, steps = {
            { index = 1, type = "collect", where = "bank", depends = {} },
            { index = 2, type = "travel", where = "own", start = true, placeId = "ah1", place = "SW AH", minutes = 10,
                depends = {} },
            { index = 3, type = "post", where = "own", depends = { 1 } },
        } }
        ns.Travel.PlaceSteps(env, plan)
        t.eq(types(plan), { "travel:bank*@SW bank", "collect:bank@SW bank", "travel:own@SW AH", "post:own" })
        t.eq({ plan.steps[1].minutes, plan.steps[3].minutes }, { 9, 1 }) -- the AH trip now from the bank
        t.eq(plan.steps[4].depends, { 2 })
        t.eq(plan.minutes, 15 + 9 + 1 - 10)
    end)
end

