-- Tests for Planner/Market.lua: pricing, order-book depth, sell chance, deposits.

return function(t)
    local function view(ns, data, key, house)
        return ns.Market.View(ns.DataFile.FieldIndex(data), data.houses[house or "normal-alliance"], key)
    end

    t.it("reads item rows into a named view, including p10/p25", function()
        local ns, data = t.fresh()
        local it = view(ns, data, "4338")
        t.eq({ it.mv, it.min, it.qty, it.p10, it.p25 }, { 1500, 600, 400, 1300, 1450 })
        t.eq(view(ns, data, "nope"), nil)
        t.eq(ns.Market.ItemId("19019:6654.1"), 19019)
    end)

    t.it("models the cheap end of the order book from min, p10 and p25", function()
        local ns, data = t.fresh()
        local M = ns.Market
        local depth = M.Depth(view(ns, data, "4338")) -- 400 listed: 40 by 1300, 100 by 1450
        t.eq(depth, { { 0, 600 }, { 40, 1300 }, { 100, 1450 } })
        t.eq(M.UnitsAtOrBelow(depth, 599), 0)
        t.near(M.UnitsAtOrBelow(depth, 950), 20, 1e-9)
        t.eq(M.UnitsAtOrBelow(depth, 5000), 100) -- nothing assumed past p25
        t.eq(M.PriceAt(depth, 20), 950)
        t.eq(M.Cost(depth, 20), 15500) -- (600 + 950) / 2 x 20
        t.eq(M.Cost(depth, 40), 38000)
    end)

    t.it("assumes one unit at min when p10/p25 are missing (format minor 0)", function()
        local ns = t.fresh()
        local depth = ns.Market.Depth({ min = 100, qty = 50 })
        t.eq(ns.Market.UnitsAtOrBelow(depth, 1000), 1)
        t.eq(ns.Market.Depth({ min = 0, qty = 0 }), {})
    end)

    t.it("undercuts the lowest listing but never posts below 0.9 x market value", function()
        local ns, data = t.fresh()
        local M = ns.Market
        local linen = view(ns, data, "2589") -- mv 28, min 25
        t.eq(M.SellPrice(linen), 25) -- floor(0.9 x 28) = 25 beats 25 - 1
        local mageweave = view(ns, data, "4338")
        t.eq(M.SellPrice(mageweave, 1499), 1498)
        t.eq(M.SellPrice(mageweave, 600), 1350)
        t.eq(M.SellPrice(mageweave, 9000), 1500) -- never above market value
    end)

    t.it("prices against the 3-day median when the latest market value spikes", function()
        local ns, data = t.fresh()
        -- Coal: cheap supply sold out, only a 2g listing left; it traded around 11s for 3 days.
        local coal = view(ns, data, "3857")
        t.eq({ coal.mv, coal.value }, { 19999, 1100 })
        t.eq(ns.Market.SellPrice(coal), 1100)
        t.eq(view(ns, data, "4338").value, 1500) -- a lower latest mv is used as is
    end)

    t.it("counts relists inside the window for sell chance and lost deposits", function()
        local ns = t.fresh()
        local p, failed, posts = ns.Market.SellChance({ sellThru = 0.6 }, 3)
        t.near(p, 0.936, 1e-9)
        t.near(failed, 0.624, 1e-9)
        t.near(posts, 1.56, 1e-9)
        p = ns.Market.SellChance({ sellThru = 0.6 }, 0.5) -- at least one post
        t.near(p, 0.6, 1e-9)
        t.eq(ns.Market.Deposit(200), 40) -- Iron Bar, 24 h: 40c measured in game
        t.eq(ns.Market.Deposit(250), 50)
        t.eq(ns.Market.Deposit(200, 8), 10) -- 8 h: 10c measured
        t.eq(ns.Market.Deposit(200, 48), 120)
    end)

    t.it("posts for 8 h only what should sell within 6 h", function()
        local M = t.fresh().Market
        t.eq(M.PostHours(0.25), 8)
        t.eq(M.PostHours(0.26), 24)
        t.eq(M.PostHours(3), 24)
    end)

    t.it("caps quantity at a quarter of expected sales, or one unit", function()
        local ns = t.fresh()
        t.eq(ns.Market.SellCap({ soldPerDay = 120 }, 3), 90)
        t.eq(ns.Market.SellCap({ soldPerDay = 0.5 }, 3), 1)
        t.eq(ns.Market.SellCap({ soldPerDay = 0.2 }, 3), 0)
    end)
end
