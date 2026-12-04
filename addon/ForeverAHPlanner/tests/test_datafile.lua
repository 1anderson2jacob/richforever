-- Tests for Core/DataFile.lua against tests/fixtures/ForeverAHData.lua (generated from
-- packages/shared/fixtures/sample-data.ts with `pnpm gen:fixture`).

return function(t)
    local GENERATED = 1764470400

    t.it("accepts the sample file and reports age", function()
        local ns, data = t.fresh()
        local c = ns.DataFile.Check(data, GENERATED + 3600)
        t.eq(c.ok, true)
        t.eq(c.age, 3600)
        t.eq(c.stale, false)
        t.eq(c.learning, false) -- historyDays = 9
    end)

    t.it("flags stale data after 6 hours", function()
        local ns, data = t.fresh()
        t.eq(ns.DataFile.Check(data, GENERATED + 7 * 3600).stale, true)
    end)

    t.it("refuses a newer major version instead of misreading it", function()
        local ns, data = t.fresh()
        data.version = ns.DataFile.SUPPORTED_MAJOR + 1
        t.eq(ns.DataFile.Check(data, GENERATED), { ok = false, reason = "addon-outdated" })
        t.truthy(ns.DataFile.ReasonText("addon-outdated"):find("update the addon"))
    end)

    t.it("reports missing or corrupt data", function()
        local ns = t.fresh()
        t.eq(ns.DataFile.Check(nil, 0).reason, "no-data")
        t.eq(ns.DataFile.Check({ version = 1 }, 0).reason, "corrupt")
    end)

    t.it("reads item rows by the file's own field names", function()
        local ns, data = t.fresh()
        local house = data.houses["normal-alliance"]
        local linen = ns.DataFile.Item(data, house, "2589")
        t.eq(linen.mv, 28)
        t.eq(linen.min, 25)
        t.eq(linen.sellThru, 0.62)
        t.eq(linen.trendPct, -4)
        t.eq(ns.DataFile.Item(data, house, "999999"), nil)
        t.eq(ns.DataFile.Item(data, house, "19019:6654.1").mv, 5000000)
    end)

    t.it("loads every chunk of the chunked layout", function()
        local _, data = t.fresh()
        local n = 0
        for _ in pairs(data.houses["normal-alliance"].items) do
            n = n + 1
        end
        t.eq(n, 14)
        t.eq(data.recipes["17187"][1], 12360)
        t.eq(data.recipeItems["12958"], { 17187, 275 }, "recipe items (minor 2)")
    end)

    t.it("resolves the faction and Blackwater houses", function()
        local ns, data = t.fresh()
        local own, neutral, err, ruleset = ns.DataFile.HousesFor(data, nil, "Alliance")
        t.eq(err, nil)
        t.eq(ruleset, "normal")
        t.eq(own.id, 111)
        t.eq(neutral.faction, "blackwater")
        local _, _, err2 = ns.DataFile.HousesFor(data, "normal", "Horde")
        t.eq(err2, "house-missing")
    end)

    t.it("asks for the ruleset when the file has several", function()
        local ns, data = t.fresh()
        data.houses["pvp-alliance"] = { ruleset = "pvp", faction = "alliance", items = {} }
        local _, _, err = ns.DataFile.HousesFor(data, nil, "Alliance")
        t.eq(err, "ruleset-unknown")
        t.eq(ns.DataFile.Rulesets(data), { "normal", "pvp" })
    end)

    t.it("maps game-rule flags to a ruleset", function()
        local ns = t.fresh()
        local R = ns.DataFile.RulesetFromRules
        t.eq(R(false, false, true), "pvp") -- verified in game, 2 Dec 2026
        t.eq(R(false, true, false), "rp") -- verified in game, 2 Dec 2026
        t.eq(R(false, true, true), "rp-pvp")
        t.eq(R(false, false, false), "normal")
        t.eq(R(true, false, false), "hardcore")
        t.eq(R(nil, nil, nil), nil) -- client without the game-rule API
    end)

    t.it("formats money and age", function()
        local ns = t.fresh()
        t.eq(ns.DataFile.FormatMoney(1234567), "123g 45s 67c")
        t.eq(ns.DataFile.FormatMoney(95), "95c")
        t.eq(ns.DataFile.FormatMoney(10000), "1g", "zero coins left out")
        t.eq(ns.DataFile.FormatMoney(900), "9s")
        t.eq(ns.DataFile.FormatMoney(10005), "1g 5c")
        t.eq(ns.DataFile.FormatMoney(0), "0c")
        t.eq(ns.DataFile.FormatAge(3 * 3600 + 12 * 60), "3h 12m")
        t.eq(ns.DataFile.FormatAge(2 * 86400 + 4 * 3600), "2d 4h")
    end)
end
