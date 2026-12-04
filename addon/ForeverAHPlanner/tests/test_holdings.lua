-- Tests for Planner/Holdings.lua: tallying bag, bank and mail readings, what plans may sell,
-- known recipes and cooldowns.

return function(t)
    local function slot(itemId, count, opts)
        opts = opts or {}
        return { itemId = itemId, count = count, link = opts.link, bound = opts.bound == true, class = opts.class or 7 }
    end

    t.it("tallies slots by item key, counting soulbound units apart", function()
        local ns = t.fresh()
        local items = ns.Holdings.Tally({
            slot(4338, 20), slot(4338, 6),
            -- A random-suffix item is keyed by its bonus id, like the collector does.
            slot(4561, 1, { class = 2, link = "|cff1eff00|Hitem:4561::::::::44:1484:::1:12721::::::|h[x]|h|r" }),
            slot(6948, 1, { class = 15, bound = true }),
            slot(999, 0),
        })
        t.eq(items["4338"], { n = 26, b = 0, c = 7 })
        t.eq(items["4561:12721"], { n = 1, b = 0, c = 2 })
        t.eq(items["6948"], { n = 1, b = 1, c = 15 })
        t.eq(items["999"], nil, "empty slots are skipped")
    end)

    t.it("merges bags, bank, mailbox and the warband bank, keeping each place's count", function()
        local ns = t.fresh()
        local H = ns.Holdings
        local state = {
            bags = { at = 1, items = H.Tally({ slot(4338, 20), slot(2589, 5) }) },
            bank = { at = 1, items = H.Tally({ slot(4338, 40) }) },
            mail = { at = 1, items = H.Tally({ slot(2589, 10) }) },
        }
        local held = H.Merge(state, { at = 1, items = H.Tally({ slot(4338, 1) }) })
        t.eq(held["4338"], { n = 61, b = 0, c = 7, bags = 20, bank = 40, warband = 1 })
        t.eq(held["2589"], { n = 15, b = 0, c = 7, bags = 5, mail = 10 })
        t.eq(H.Merge({}, nil), {}, "nothing read yet")
    end)

    t.it("sells only unbound trade goods and consumables as they are", function()
        local ns = t.fresh()
        local H = ns.Holdings
        t.eq(H.Sellable({ n = 10, b = 0, c = 7 }), 10, "trade goods")
        t.eq(H.Sellable({ n = 3, b = 0, c = 0 }), 3, "consumables (potions)")
        t.eq(H.Sellable({ n = 4, b = 1, c = 0 }), 3, "soulbound units don't count")
        t.eq(H.Sellable({ n = 1, b = 0, c = 4 }), 0, "armor")
        t.eq(H.Sellable({ n = 1, b = 0, c = 2 }), 0, "weapons")
        t.eq(H.Sellable({ n = 1, b = 0, c = 9 }), 0, "recipes")
        t.eq(H.Sellable({ n = 1, b = 0, c = 12 }), 0, "quest items")
        t.eq(H.Sellable({ n = 1, b = 0 }), 0, "unknown class")
    end)

    t.it("lists what you could sell, most valuable first, valued at the house's market value", function()
        local ns, data = t.fresh()
        local H = ns.Holdings
        local held = H.Merge({ bags = { at = 1, items = H.Tally({
            slot(4338, 20), -- Mageweave, value 1500
            slot(2589, 100), -- Linen, value 28
            slot(15226, 1, { class = 4 }), -- a green: not sold as is
        }) } })
        local list, other = H.ForSale(held, ns.DataFile.FieldIndex(data), data.houses["normal-alliance"])
        t.eq(#list, 2)
        t.eq({ list[1].key, list[1].units, list[1].total }, { "4338", 20, 30000 })
        t.eq({ list[2].key, list[2].total }, { "2589", 2800 })
        t.eq(other, 1)
    end)

    t.it("reads recipe rows by the file's recipe field names", function()
        local ns, data = t.fresh()
        local r = ns.Holdings.Recipe(data, 17187)
        t.eq({ r.item, r.qty, r.skillLine, r.cooldown, r.cdCategory }, { 12360, 1, 171, 169200, 310 })
        t.eq(r.reagents, { ["12359"] = 1, ["12363"] = 1 })
        t.eq(ns.Holdings.Recipe(data, 1), nil)
        t.eq(ns.Holdings.Recipe(nil, 17187), nil)
    end)

    t.it("saves a profession window's recipes, replacing that profession's list", function()
        local ns, data = t.fresh()
        local H = ns.Holdings
        local state = {}
        local inFile = H.SaveRecipes(state, data, { skillLine = 171, name = "Alchemy", rank = 280, max = 300,
            known = { 17187, 99999 } }, 100)
        t.eq(inFile, 1, "99999 isn't in the sample file")
        t.eq(state.recipes["171"].ids, { 17187, 99999 })
        t.eq(H.Known(state), { [99999] = true, [17187] = true })
        H.SaveRecipes(state, data, { skillLine = 171, name = "Alchemy", known = { 17187 } }, 200)
        t.eq(H.Known(state), { [17187] = true }, "a new reading replaces the old")
        H.SaveRecipes(state, data, { skillLine = 202, name = "Engineering", known = { 3931 } }, 200)
        t.eq(H.Known(state), { [17187] = true, [3931] = true }, "professions are kept apart")
        -- Learning one adds it to its profession's list, once.
        state.recipes["171"].ids = {}
        t.eq(H.Learned(state, data, 17187), true)
        t.eq(H.Learned(state, data, 17187), false)
        t.eq(H.Learned(state, data, 7428), false, "Enchanting's list hasn't been read")
    end)

    t.it("a transmute starts the cooldown of every known transmute; the window's reading wins", function()
        local ns, data = t.fresh()
        local H = ns.Holdings
        -- A second transmute in the same category (310), as Alchemy has several.
        data.recipes["17559"] = { 7078, 1, { ["7082"] = 1 }, 171, 275, 290, 82800, 310 }
        local state = {}
        H.SaveRecipes(state, data, { skillLine = 171, name = "Alchemy", known = { 17187, 17559 } }, 0)
        t.eq(#H.Cooldowns(state, data, 1000), 2)
        t.eq(H.Cooldowns(state, data, 1000)[1].left, nil, "not read yet")
        t.eq(H.OnCast(state, data, 2330, 1000), false, "a recipe without a cooldown")
        t.eq(H.OnCast(state, data, 17187, 1000), true)
        t.eq(state.cooldowns, { [17187] = 1000 + 169200, [17559] = 1000 + 169200 })
        local list = H.Cooldowns(state, data, 2000)
        t.eq(list[1].left, 169200 - 1000)
        H.SetCooldown(state, 17559, 0, 3000)
        list = H.Cooldowns(state, data, 3000)
        t.eq({ list[1].spellId, list[1].left }, { 17559, 0 }, "ready first")
    end)
end
