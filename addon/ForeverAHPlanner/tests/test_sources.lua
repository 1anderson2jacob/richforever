-- Tests for recipe sources (data file minor 4: Planner/Sources.lua, Candidates.LearnSources) and
-- the plans that use them: trainers at list prices, vendors the sources name (an untimed trip
-- there), recipe items you hold; quests and drops are information only.

return function(t)
    local GOLD = 10000

    local function context(ns, data, opts)
        return ns.Candidates.Context(data, data.houses["normal-alliance"], data.houses["normal-blackwater"], 3, opts)
    end

    local function env(data, overrides)
        local e = {
            data = data, own = data.houses["normal-alliance"], neutral = data.houses["normal-blackwater"],
            gold = 100 * GOLD, goldTarget = 1 * GOLD, windowDays = 3, maxCapital = 0, sessionMinutes = 60,
            historyDays = 9, learningDays = 3, learning = false, stale = false, faction = "Alliance",
        }
        for k, v in pairs(overrides or {}) do
            e[k] = v
        end
        return e
    end

    t.it("finds every way to learn a recipe: list trainers, vendors of your faction, cheapest first", function()
        local ns, data = t.fresh()
        local all = ns.Candidates.LearnSources(context(ns, data, { faction = "Alliance" }))
        -- Minor Healing Potion: any Alchemy trainer, 1s list price.
        t.eq(#all[2330], 1)
        t.eq({ all[2330][1].how, all[2330][1].price, all[2330][1].trainer, all[2330][1].listed, all[2330][1].level },
            { "trainer", 100, true, true, 1 })
        -- Arcanite: Pestlezugg's 5g beats the AH's 9g listing.
        local arcanite = all[17187]
        t.eq({ arcanite[1].how, arcanite[1].price, arcanite[1].npc, arcanite[1].zone, arcanite[1].itemId },
            { "vendor", 50000, "Alchemist Pestlezugg", "Tanaris", 12958 })
        t.eq({ arcanite[2].how, arcanite[2].price }, { "ah", 90000 })
        -- Only drops and quests teach 7428: nothing plans can buy. Jubie's price isn't known.
        t.eq(all[7428], nil)
        t.eq(all[3931], nil)
    end)

    t.it("leaves out the other faction's vendors, unmet reputation, specializations and guesses", function()
        local ns, data = t.fresh()
        data.recipeSources["17187"].vendors[1].side = "H"
        local all = ns.Candidates.LearnSources(context(ns, data, { faction = "Alliance" }))
        t.eq(all[17187][1].how, "ah", "a Horde vendor: the AH's listing")
        data.recipeSources["17187"].vendors[1].side = nil
        data.recipeSources["17187"].rep = { 529, "Argent Dawn", 5 }
        t.eq(ns.Candidates.LearnSources(context(ns, data, { faction = "Alliance" }))[17187][1].how, "ah",
            "Honored with the Argent Dawn: standing unknown")
        t.eq(ns.Candidates.LearnSources(context(ns, data, { faction = "Alliance", standings = { [529] = 4 } }))[17187][1].how,
            "ah", "only Friendly")
        t.eq(ns.Candidates.LearnSources(context(ns, data, { faction = "Alliance", standings = { [529] = 5 } }))[17187][1].how,
            "vendor", "Honored")
        data.recipeSources["2330"].spec = "Gnomish"
        t.eq(ns.Candidates.LearnSources(context(ns, data, {}))[2330], nil, "a specialization: can't tell you have it")
        data.recipeSources["2330"].spec, data.recipeSources["2330"].unsure = nil, true
        t.eq(ns.Candidates.LearnSources(context(ns, data, {}))[2330], nil, "a trainer that's only a guess")
    end)

    t.it("prefers what you've seen in game: a held recipe item, a recorded merchant's price", function()
        local ns, data = t.fresh()
        local held = ns.Holdings.Merge({ bank = { items = { ["12958"] = { n = 1, b = 0, c = 9 } } } })
        local all = ns.Candidates.LearnSources(context(ns, data, { held = held }))
        t.eq({ all[17187][1].how, all[17187][1].price, all[17187][1].held }, { "held", 0, "bank" })
        local merchants = { { npc = "Alchemist Pestlezugg", name = "Gadgetzan", items = { [12958] = 45000 } } }
        all = ns.Candidates.LearnSources(context(ns, data, { merchants = merchants }))
        t.eq({ all[17187][1].price, all[17187][1].recorded, all[17187][1].zone }, { 45000, true, "Gadgetzan" })
    end)

    t.it("picks the cheapest source your skill allows", function()
        local ns, data = t.fresh()
        data.recipeSources = nil
        local ctx = context(ns, data, { professions = { [171] = 280 },
            trainers = { [17187] = { cost = 50000, level = 285 } } })
        local list = ns.Candidates.Learnable(ctx)
        t.eq({ list[1].spellId, list[1].how, list[1].price }, { 17187, "ah", 90000 }, "the trainer's needs 285")
        t.eq(ns.Candidates.BestSource(ns.Candidates.LearnSources(ctx)[17187]).price, 50000, "at any skill")
    end)

    t.it("plans buy a vendor's recipe there, with an untimed trip to the NPC the sources name", function()
        local ns, data = t.fresh()
        local invest = ns.Plans.BuildAll(env(data, { professions = { [171] = 280 }, known = { [2330] = true },
            paybackDays = 14 })).invest
        local kinds = {}
        for _, s in ipairs(invest.steps) do
            kinds[#kinds + 1] = s.type
        end
        t.eq(kinds, { "travel", "vendorbuy", "learn" })
        local trip, buy, learn = invest.steps[1], invest.steps[2], invest.steps[3]
        t.eq({ trip.where, trip.detour, trip.npc, trip.place, trip.unknown, trip.minutes },
            { "vendor", true, "Alchemist Pestlezugg", "Tanaris", true, nil })
        t.eq({ buy.itemId, buy.price, buy.teaches, buy.npc, buy.place, buy.listed }, { 12958, 50000, 17187,
            "Alchemist Pestlezugg", "Tanaris", true })
        t.truthy(buy.payback > 0)
        t.eq({ learn.spellId, learn.depends }, { 17187, { 2 } })
        -- Recorded there: the trip is to the merchant you saw, and named by it.
        local places = { merchant = { { npc = "Alchemist Pestlezugg", name = "Gadgetzan", map = 1446, x = 0.5, y = 0.5,
            items = { [12958] = 45000 } } } }
        invest = ns.Plans.BuildAll(env(data, { professions = { [171] = 280 }, known = { [2330] = true }, paybackDays = 14,
            places = places, merchants = places.merchant })).invest
        local unknownTrip, vendorStep = false, nil
        for _, s in ipairs(invest.steps) do
            unknownTrip = unknownTrip or s.unknown == true
            if s.type == "vendorbuy" then
                vendorStep = s
            end
        end
        t.eq({ vendorStep.price, vendorStep.npc, vendorStep.place, unknownTrip }, { 45000, "Alchemist Pestlezugg", "Gadgetzan", false })
    end)

    t.it("plans train a recipe at a trainer's list price, and learn one you hold without buying it", function()
        local ns, data = t.fresh()
        local invest = ns.Plans.BuildAll(env(data, { professions = { [171] = 280 }, known = { [17187] = true },
            paybackDays = 14 })).invest
        local train
        for _, s in ipairs(invest.steps) do
            if s.type == "train" then
                train = s
            end
        end
        t.eq({ train.spellId, train.price, train.listed }, { 2330, 100, true })
        local held = ns.Holdings.Merge({ bags = { items = { ["12958"] = { n = 1, b = 0, c = 9 } } } })
        invest = ns.Plans.BuildAll(env(data, { professions = { [171] = 280 }, known = { [2330] = true }, paybackDays = 14,
            held = held })).invest
        t.eq(#invest.steps, 1)
        t.eq({ invest.steps[1].type, invest.steps[1].held, invest.steps[1].depends }, { "learn", "bags", {} })
    end)

    t.it("describes a recipe's sources: trainers, vendors of your faction, quests, likeliest drops", function()
        local ns, data = t.fresh()
        local money = ns.DataFile.FormatMoneyShort
        t.eq(ns.Sources.Describe(ns.Sources.Get(data, 2330), "A", money),
            { "Learned at skill 1.", "Trainer: any trainer of the profession for " .. money(100) .. "." })
        local lines = ns.Sources.Describe(ns.Sources.Get(data, 7428), "A", money)
        t.eq(lines, {
            "Learned at skill 80 (Classic's source, not yet confirmed for Forever).",
            "Quest: A Cleansing Draught, Ashenvale, level 22 (Alliance).",
            "Drop: Defias Pillager, Westfall, 0.8%.",
            "World drop from creatures of level 15-30.",
        })
        t.eq(#ns.Sources.Describe(ns.Sources.Get(data, 7428), "H", money), 3, "the Alliance quest left out")
        t.eq(ns.Sources.Describe(ns.Sources.Get(data, 3931), "A", money)[2], "Vendor: Jubie Gadgetspring, Azshara"
            .. " (Alliance), limited stock.")
        t.eq(ns.Sources.Describe(nil, "A", money), {})
    end)
end
