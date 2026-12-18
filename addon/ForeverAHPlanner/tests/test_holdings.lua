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

    t.it("tells whether two tallies or profession lists are the same", function()
        local ns = t.fresh()
        local H = ns.Holdings
        local bags = H.Tally({ slot(4338, 20), slot(2589, 5) })
        t.truthy(H.SameItems(bags, H.Tally({ slot(2589, 5), slot(4338, 6), slot(4338, 14) })), "moved and split")
        t.truthy(not H.SameItems(bags, H.Tally({ slot(4338, 20), slot(2589, 4) })), "one used")
        t.truthy(not H.SameItems(bags, H.Tally({ slot(4338, 20) })), "one gone")
        t.truthy(not H.SameItems(bags, H.Tally({ slot(4338, 20), slot(2589, 5), slot(765, 1) })), "one new")
        t.truthy(not H.SameItems(bags, H.Tally({ slot(4338, 20, { bound = true }), slot(2589, 5) })), "now soulbound")
        t.truthy(H.SameItems(nil, {}), "nothing read yet")
        local alch = { name = "Alchemy", skillLine = 171, rank = 280, max = 300 }
        local herb = { name = "Herbalism", skillLine = 182, rank = 300, max = 300 }
        t.truthy(H.SameProfessions({ alch, herb }, { alch, { name = "Herbalism", skillLine = 182, rank = 300, max = 300 } }))
        t.truthy(not H.SameProfessions({ alch, herb }, { alch, { name = "Herbalism", skillLine = 182, rank = 299, max = 300 } }),
            "a skill-up")
        t.truthy(not H.SameProfessions({ alch, herb }, { alch }), "one dropped")
        t.truthy(not H.SameProfessions(nil, { alch }), "first reading")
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
        -- The settings tab's bank / bags switches: only the places asked for count.
        local bagsOnly = H.Merge(state, { at = 1, items = H.Tally({ slot(4338, 1) }) }, { bags = true, mail = true })
        t.eq(bagsOnly["4338"], { n = 20, b = 0, c = 7, bags = 20 })
        t.eq(bagsOnly["2589"], { n = 15, b = 0, c = 7, bags = 5, mail = 10 })
        local bankOnly = H.Merge(state, { at = 1, items = H.Tally({ slot(4338, 1) }) }, { bank = true, warband = true })
        t.eq(bankOnly["4338"], { n = 41, b = 0, c = 7, bank = 40, warband = 1 })
        t.eq(bankOnly["2589"], nil)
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

    t.it("sells unbound gear a recipe makes (leveling leftovers), never gear you found", function()
        local ns, data = t.fresh()
        local H = ns.Holdings
        t.eq(H.Sellable({ n = 3, b = 0, c = 4 }, true), 3, "crafted armor")
        t.eq(H.Sellable({ n = 3, b = 1, c = 2 }, true), 2, "crafted weapons; soulbound units don't count")
        t.eq(H.Sellable({ n = 1, b = 0, c = 9 }, true), 0, "a recipe item still isn't sold")
        -- A made-up Tailoring recipe making a vest (900041).
        data.recipes["900040"] = { 900041, 1, { ["2589"] = 3 }, 197, 70, 110, 0, 0, 0, {} }
        t.eq({ H.Crafted(data, "900041"), H.Crafted(data, "900041:1234.5"), H.Crafted(data, "15226"),
            H.Crafted(nil, "900041") }, { true, true, false, false })
        local held = H.Merge({ bags = { at = 1, items = H.Tally({
            slot(900041, 4, { class = 4 }), -- the vests: sold
            slot(15226, 1, { class = 4 }), -- a green you found: kept
        }) } })
        local list, other = H.ForSale(held, ns.DataFile.FieldIndex(data), data.houses["normal-alliance"], data)
        t.eq({ #list, list[1].key, list[1].units, other }, { 1, "900041", 4, 1 })
        local ctx = ns.Candidates.Context(data, data.houses["normal-alliance"], nil, 7, { held = held })
        t.eq({ ctx.pool["900041"].sell, ctx.pool["15226"].sell }, { 4, 0 })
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

    t.it("reads known recipes from the spell API, keeping a window's recipes the data file lacks", function()
        local ns, data = t.fresh()
        local H = ns.Holdings
        local state = { professions = { at = 0, list = {
            { name = "Alchemy", skillLine = 171, rank = 280, max = 300 },
            { name = "Herbalism", skillLine = 182, rank = 300, max = 300 },
            { name = "Engineering", skillLine = 202, rank = 100, max = 150 } } } }
        local knows = { [17187] = true }
        local asked = {}
        local function isKnown(id)
            asked[#asked + 1] = id
            return knows[id] == true
        end
        -- No window opened: Alchemy's and Engineering's lists come from the spell API alone;
        -- Herbalism crafts nothing; Enchanting (333) isn't yours, so its recipes aren't asked about.
        t.eq(H.ReadKnownSpells(state, data, isKnown, 100), true)
        table.sort(asked)
        t.eq(asked, { 2330, 3931, 17187 })
        t.eq(state.recipes["171"], { name = "Alchemy", at = 100, ids = { 17187 }, rank = 280, max = 300, inFile = 1 })
        t.eq(state.recipes["202"].ids, {}, "a crafting profession with no recipes known is still read")
        t.eq(state.recipes["182"], nil)
        t.eq(H.ProfessionRanks(state)[171], 280, "read, so plans may suggest recipes to learn")
        -- Nothing new: no change (plans aren't rebuilt).
        t.eq(H.ReadKnownSpells(state, data, isKnown, 200), false)
        -- A window's reading also listed a recipe the data file doesn't have: it stays.
        H.SaveRecipes(state, data, { skillLine = 171, name = "Alchemy", rank = 285, max = 300,
            known = { 17187, 99999 } }, 300)
        knows[2330] = true -- learned while the addon was off
        t.eq(H.ReadKnownSpells(state, data, isKnown, 400), true)
        t.eq(state.recipes["171"], { name = "Alchemy", at = 400, ids = { 2330, 17187, 99999 }, rank = 285, max = 300,
            inFile = 2 })
        -- The client can't say: nothing changes.
        t.eq(H.ReadKnownSpells(state, data, function() return nil end, 500), false)
        t.eq(state.recipes["171"].at, 400)
    end)

    t.it("refreshes bank counts away from the bank: the last reading's items and known reagents", function()
        local ns, data = t.fresh()
        local H = ns.Holdings
        local state = { bank = { at = 50, items = {
            ["4338"] = { n = 40, b = 2, c = 7 },
            ["4561:12721"] = { n = 1, b = 0, c = 2 },
            ["2589"] = { n = 10, b = 0, c = 7 } } } }
        H.SaveRecipes(state, data, { skillLine = 171, name = "Alchemy", known = { 2330 } }, 0)
        local bank = { [4338] = 40, [2589] = 10 }
        local asked = {}
        local function count(id)
            asked[#asked + 1] = id
            return bank[id] or 0
        end
        local function classOf() return 7 end
        t.eq(H.RefreshBank(state, data, count, classOf, 100), false, "nothing changed")
        table.sort(asked)
        t.eq(asked, { 765, 2447, 2589, 3371, 4338, 6218, 6339, 9149, 11130, 11145, 13503, 16207 },
            "the reading's plain items, Minor Healing Potion's reagents and every recipe's tools")
        -- Taken out and put in while the addon was off.
        bank[4338], bank[2589], bank[2447] = 1, nil, 20
        t.eq(H.RefreshBank(state, data, count, classOf, 200), true)
        t.eq(state.bank, { at = 50, items = {
            ["4338"] = { n = 1, b = 1, c = 7 },
            ["4561:12721"] = { n = 1, b = 0, c = 2 },
            ["2447"] = { n = 20, b = 0, c = 7 } } })
        -- The client can't say: nothing changes.
        t.eq(H.RefreshBank(state, data, function() return nil end, classOf, 300), false)
        t.eq(state.bank.items["4338"].n, 1)
        -- Never visited: a reagent the game counts there makes a reading.
        local fresh = {}
        H.SaveRecipes(fresh, data, { skillLine = 171, name = "Alchemy", known = { 2330 } }, 0)
        t.eq(H.RefreshBank(fresh, data, function(id) return id == 765 and 5 or 0 end, classOf, 400), true)
        t.eq(fresh.bank, { at = 400, items = { ["765"] = { n = 5, b = 0, c = 7 } } })
        -- `extra` items (the login sweep's) are asked about too.
        t.eq(H.RefreshBank(fresh, data, function(id) return (id == 765 or id == 4338) and 5 or 0 end, classOf, 500,
            { 4338 }), true)
        t.eq(fresh.bank.items["4338"], { n = 5, b = 0, c = 7 })
    end)

    t.it("reads cooldowns from the spell API: the game's reading wins", function()
        local ns, data = t.fresh()
        local H = ns.Holdings
        data.recipes["17559"] = { 7078, 1, { ["7082"] = 1 }, 171, 275, 290, 82800, 310 }
        local state = {}
        H.SaveRecipes(state, data, { skillLine = 171, name = "Alchemy", known = { 17187, 17559, 2330 } }, 0)
        local left = { [17187] = 7200, [17559] = 0, [2330] = 50 }
        local asked = {}
        local function read(id)
            asked[#asked + 1] = id
            return left[id]
        end
        -- Never read: time left is saved, "ready" too; a recipe without a cooldown isn't asked.
        local readings, changed = H.ReadSpellCooldowns(state, data, read, 1000)
        t.eq(changed, 2)
        t.eq(state.cooldowns, { [17187] = 8200, [17559] = 0 })
        t.eq({ readings[1].spellId, readings[1].left, readings[2].spellId }, { 17187, 7200, 17559 })
        table.sort(asked)
        t.eq(asked, { 17187, 17559 }, "only known recipes with a cooldown")
        -- Seconds of drift between readings change nothing (plans aren't rebuilt for it).
        left[17187] = 7170
        local _, drift = H.ReadSpellCooldowns(state, data, read, 1031)
        t.eq({ drift, state.cooldowns[17187] }, { 0, 8200 })
        -- A cast made while the addon was off: the new time left is saved.
        left[17187], left[17559] = 6200, 169000
        local _, cast = H.ReadSpellCooldowns(state, data, read, 2000)
        t.eq({ cast, state.cooldowns[17559] }, { 1, 171000 })
        -- "Ready" while a saved cooldown still runs: the game is right (checked in game 10 Dec 2026).
        left[17187], left[17559] = 5200, 0
        local _, ready = H.ReadSpellCooldowns(state, data, read, 3000)
        t.eq({ ready, state.cooldowns[17559] }, { 1, 0 })
        -- "Ready" for one already over changes nothing.
        local _, over = H.ReadSpellCooldowns(state, data, read, 3000)
        t.eq(over, 0)
        -- Unreadable: nothing changes.
        left = {}
        readings, changed = H.ReadSpellCooldowns(state, data, read, 3000)
        t.eq({ #readings, changed }, { 0, 0 })
    end)

    t.it("records a trainer: services matched to recipes by name, the profession by majority", function()
        local ns, data = t.fresh()
        local H = ns.Holdings
        local names = { [2330] = "Minor Healing Potion", [17187] = "Transmute: Arcanite", [7428] = "Enchant Bracer - Minor Deflect",
            [3931] = "Coarse Dynamite" }
        local index = H.RecipeNameIndex(data, function(id) return names[id] end)
        t.eq(index["Minor Healing Potion"], { 2330 })
        local trainers = {}
        local reading = { tradeskill = true, filters = { available = true, unavailable = true, used = false }, services = {
            { name = "Minor Healing Potion", type = "available", cost = 100, skill = "Alchemy", level = 1 },
            { name = "Transmute: Arcanite", type = "unavailable", cost = 50000, skill = "Alchemy", level = 275 },
            { name = "Artisan Alchemy", type = "available", cost = 500000, skill = "Alchemy", level = 225, step = true },
            { name = "Elixir of Something New", type = "available", cost = 300, skill = "Alchemy", level = 40 },
            -- A rank listed among the services: named after the profession, as rank spells are.
            { name = "Alchemy", type = "used", cost = 10000, skill = "Alchemy", level = 125, charLevel = 20 },
        } }
        local saved = H.SaveTrainer(trainers, data, reading, index, 1000)
        t.eq({ saved.skillLine, saved.name, saved.matched, saved.unmatched }, { 171, "Alchemy", 2, { "Elixir of Something New" } })
        t.eq(trainers[171].recipes, { [2330] = { cost = 100, level = 1 }, [17187] = { cost = 50000, level = 275 } })
        t.eq(trainers[171].ranks, { [4] = { cost = 500000, skill = 225 }, [3] = { cost = 10000, skill = 125, level = 20 } })
        t.eq(saved.ranks, { { tier = 4, cost = 500000 }, { tier = 3, cost = 10000 } })
        t.eq(H.RankCosts(trainers), { [171] = { [3] = 10000, [4] = 500000 } })
        t.eq(H.RankCosts({ [185] = { recipes = {}, rank = { name = "Cooking", cost = 700, level = 50 } } }),
            { [185] = { [2] = 700 } }, "a reading from before ranks were kept per tier")
        t.eq(ns.Ranks.TierOfService({ subtext = "Journeyman", level = 0 }), 2, "the subtext names the rank")
        -- Another visit adds to it; a class trainer (nothing matches) records nothing.
        H.SaveTrainer(trainers, data, { services = { { name = "Coarse Dynamite", cost = 60, level = 90 } } }, index, 2000)
        t.eq(trainers[202].recipes[3931], { cost = 60, level = 90 })
        t.eq(H.SaveTrainer(trainers, data, { services = { { name = "Fireball", cost = 10, level = 0 } } }, index, 3000), nil)
        t.eq(H.TrainerRecipes(trainers)[17187], { cost = 50000, level = 275 })
        -- Two Alchemy recipes named alike (as 65 names are on Forever): the yellow skill picks one;
        -- a known one wins for a service marked known; a full tie is left out.
        data.recipes["900001"] = { 118, 1, { ["2447"] = 1 }, 171, 140, 160, 0, 0 }
        data.recipes["900002"] = { 118, 1, { ["2447"] = 1 }, 171, 30, 70, 0, 0 }
        local twins = H.RecipeNameIndex(data, function(id) return (id == 900001 or id == 900002) and "Twin Potion" or names[id] end)
        local function save(sv, known)
            local tr = {}
            local out = H.SaveTrainer(tr, data, { services = { sv, { name = "Minor Healing Potion", cost = 1, level = 1 } } },
                twins, 1, known)
            return tr[171].recipes, out
        end
        t.truthy(save({ name = "Twin Potion", cost = 5, level = 25 })[900002], "yellow 30 is just above 25")
        t.truthy(save({ name = "Twin Potion", cost = 5, level = 100 })[900001], "only yellow 140 is at or above 100")
        t.truthy(save({ name = "Twin Potion", type = "used", cost = 5, level = 25 }, { [900001] = true })[900001],
            "the one you know")
        data.recipes["900002"][5] = 140
        local recipes, out = save({ name = "Twin Potion", cost = 5, level = 100 })
        t.eq({ recipes[900001], recipes[900002], out.unclear }, { nil, nil, { "Twin Potion" } })
    end)
end
