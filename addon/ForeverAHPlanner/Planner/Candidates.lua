-- Candidate actions: buy an item on one auction house and sell it somewhere else, valued by
-- expected profit after the AH cut, deposits, unsold leftovers and risk. Three kinds share one
-- evaluator:
--   flip       buy the cheap end of a house, repost there      (source == sink)
--   arbitrage  buy on the faction house, sell on Blackwater, or the reverse
--   vendor     buy listings below the vendor price, sell them to a vendor
-- Pure Lua 5.1 (no WoW API).

local _, ns = ...
ns = ns or {}

local Candidates = {}
ns.Candidates = Candidates

Candidates.AH_MARGIN = 0.10 -- buy only where the expected net beats the price by 10%
Candidates.VENDOR_MARGIN = 0.02
Candidates.MIN_PROFIT = 500 -- copper after risk; smaller actions are not worth a step
Candidates.MIN_CONF = 0.05 -- below this the sale-rate numbers are noise
-- Arbitrage out of a busier market: the destination's price may be at most this multiple of
-- the source's. A bigger, lasting gap against a liquid market means the destination's price
-- or sales aren't real (troll listings, cancel-and-relist counted as sales). Seen on 2 Dec 2026:
-- Gold Bar 12s on Alliance (700 sold/day) vs 2g 10s on Blackwater (7 listed).
Candidates.ARB_MAX_RATIO = 3
Candidates.BUY_MINUTES = 1
Candidates.POST_MINUTES = 0.5
Candidates.VENDOR_MINUTES = 0.5

--- Planning context: the houses a character trades on and the market data behind them.
--- own / neutral are house tables from DataFile.HousesFor; neutral may be nil.
function Candidates.Context(data, own, neutral, days)
    local houses = { own = own }
    if neutral and neutral ~= own then
        houses.neutral = neutral
    end
    return {
        data = data,
        fields = ns.DataFile.FieldIndex(data),
        houses = houses,
        days = days,
    }
end

local function vendorSellOf(ctx, itemId)
    local s = ctx.data.static[tostring(itemId)]
    return s and s.vendorSell or 0
end

--- Evaluate buying `key` in house `src` ("own"/"neutral") to sell at `sink` ("own"/"neutral"/
--- "vendor") within ctx.days. `maxQty` optionally limits the quantity (to fit a budget).
--- Returns a candidate table, or nil when the action isn't worth doing.
function Candidates.Evaluate(ctx, key, src, sink, maxQty)
    local Market = ns.Market
    local srcHouse = ctx.houses[src]
    local it = Market.View(ctx.fields, srcHouse, key)
    if not it or it.min <= 0 or it.qty <= 0 then
        return nil
    end
    local itemId = Market.ItemId(key)
    local vendorSell = vendorSellOf(ctx, itemId)
    local depth = Market.Depth(it)
    local days = ctx.days

    local c = {
        key = key,
        itemId = itemId,
        src = src,
        sink = sink,
        neutral = src == "neutral" or sink == "neutral",
        vendorSell = vendorSell,
    }

    if sink == "vendor" then
        if vendorSell <= 0 or it.min >= vendorSell then
            return nil
        end
        c.kind = "vendor"
        c.maxBuy = math.floor(vendorSell / (1 + Candidates.VENDOR_MARGIN))
        local units = math.floor(Market.UnitsAtOrBelow(depth, c.maxBuy))
        if maxQty then
            units = math.min(units, maxQty)
        end
        if units < 1 then
            return nil
        end
        c.qty = units
        c.cost = Market.Cost(depth, units)
        c.sellPrice = vendorSell
        c.pSold = 1
        c.revenue = units * vendorSell
        c.deposit = 0
        c.risk = 0
        c.capital = c.cost
        c.days = 0
        c.minutes = Candidates.BUY_MINUTES + Candidates.VENDOR_MINUTES
        c.conf, c.vol, c.sellThru = 1, 0, 1
    else
        local dst = Market.View(ctx.fields, ctx.houses[sink], key)
        if not dst or dst.value <= 0 or dst.soldPerDay <= 0 or dst.sellThru <= 0 or dst.conf < Candidates.MIN_CONF then
            return nil
        end
        -- Quick reject: nothing sells above market value, so a source floor near it can't pay.
        if it.min * (1 + Candidates.AH_MARGIN) >= dst.value then
            return nil
        end
        if src ~= sink then
            local busierSource = it.soldPerDay > dst.soldPerDay and it.qty > dst.qty
            if busierSource and dst.value > Candidates.ARB_MAX_RATIO * it.value then
                return nil
            end
        end
        local cap = Market.SellCap(dst, days)
        if maxQty then
            cap = math.min(cap, maxQty)
        end
        if cap < 1 then
            return nil
        end
        local cut = ctx.houses[sink].cut or 0
        -- Duration: 8 h when the units should sell within 6 h, else 24 h (Market.PostHours). The
        -- sale chance and relist count stay on the 24 h clock, so a short post only lowers the
        -- deposit at risk. Sized first on the whole sell cap, then settled on the units bought.
        local hours = Market.PostHours(Market.DaysToSell(dst, cap, days))
        local deposit = Market.Deposit(vendorSell, hours)
        local pSold, failedPosts, posts = Market.SellChance(dst, days)
        local function netPerUnit(price, daysHeld)
            local net = pSold * price * (1 - cut) + (1 - pSold) * vendorSell - deposit * failedPosts
            return net, Market.RiskPerUnit(dst, price, pSold, daysHeld)
        end

        -- Size the buy against the price before our purchase (worst case), then price the sale
        -- against what is left: buying the cheap end only raises the lowest listing.
        local price0 = Market.SellPrice(dst)
        local net0, risk0 = netPerUnit(price0, Market.DaysToSell(dst, cap, days))
        c.maxBuy = math.floor((net0 - risk0) / (1 + Candidates.AH_MARGIN))
        if src ~= sink then
            -- Buy the cheap end only: never pay more than the source house's own market value.
            c.maxBuy = math.min(c.maxBuy, it.value)
        end
        local units = math.min(cap, math.floor(Market.UnitsAtOrBelow(depth, c.maxBuy)))
        if units < 1 then
            return nil
        end
        local price = price0
        if src == sink then
            price = math.max(price0, Market.SellPrice(dst, Market.PriceAt(depth, units)))
        end
        local daysHeld = Market.DaysToSell(dst, units, days)
        hours = Market.PostHours(daysHeld) -- fewer units than the cap may sell fast enough for 8 h
        deposit = Market.Deposit(vendorSell, hours)
        local net, risk, priceRisk = netPerUnit(price, daysHeld)

        c.kind = src == sink and "flip" or "arbitrage"
        c.qty = units
        c.cost = Market.Cost(depth, units)
        c.sellPrice = price
        c.pSold = pSold
        c.revenue = math.floor(units * (net + deposit * failedPosts))
        c.deposit = deposit
        c.postHours = hours
        c.risk = math.floor(units * risk)
        c.priceRisk = math.floor(units * priceRisk) -- the part from price swings; the rest is data
        c.capital = c.cost + units * deposit
        c.days = daysHeld
        c.minutes = Candidates.BUY_MINUTES + Candidates.POST_MINUTES * posts
        c.conf, c.vol, c.sellThru, c.soldPerDay = dst.conf, dst.vol, dst.sellThru, dst.soldPerDay
        c.value = dst.value -- the sink's market value, for the live post check
        -- Lowest price worth posting at: below this the sale no longer covers what we paid.
        c.minSell = math.ceil(c.cost / units / (1 - cut))
        c.depositLoss = math.floor(units * deposit * failedPosts)
    end

    c.depositLoss = c.depositLoss or 0
    c.profit = c.revenue - c.depositLoss - c.cost
    c.avgBuy = c.cost / c.qty
    if c.profit - c.risk < Candidates.MIN_PROFIT then
        return nil
    end
    return c
end

local SINKS = { "own", "neutral", "vendor" }

--- The checks in Evaluate that don't depend on the selling window or quantity: false when the
--- action can't pay in any window. `it` is the source view.
local function viable(ctx, it, key, src, sink)
    local Market = ns.Market
    if sink == "vendor" then
        local vendorSell = vendorSellOf(ctx, it.itemId)
        return vendorSell > 0 and it.min < vendorSell
    end
    local dst = Market.View(ctx.fields, ctx.houses[sink], key)
    if not dst or dst.value <= 0 or dst.soldPerDay <= 0 or dst.sellThru <= 0 or dst.conf < Candidates.MIN_CONF then
        return false
    end
    if it.min * (1 + Candidates.AH_MARGIN) >= dst.value then
        return false
    end
    if src ~= sink then
        local busierSource = it.soldPerDay > dst.soldPerDay and it.qty > dst.qty
        if busierSource and dst.value > Candidates.ARB_MAX_RATIO * it.value then
            return false
        end
    end
    return true
end

--- Every (key, src, sink) that passes the window-independent checks: a few dozen of ~20,000
--- items. Plans evaluate several windows; scanning every item once instead of once per window
--- is what keeps opening the plan window from freezing the game.
function Candidates.Shortlist(ctx)
    local Market = ns.Market
    local keys = {}
    for _, house in pairs(ctx.houses) do
        for key in pairs(house.items) do
            keys[key] = true
        end
    end
    local list = {}
    for key in pairs(keys) do
        for src, house in pairs(ctx.houses) do
            local it = Market.View(ctx.fields, house, key)
            if it and it.min > 0 and it.qty > 0 then
                it.itemId = Market.ItemId(key)
                for _, sink in ipairs(SINKS) do
                    if (sink == "vendor" or ctx.houses[sink]) and viable(ctx, it, key, src, sink) then
                        list[#list + 1] = { key = key, src = src, sink = sink }
                    end
                end
            end
        end
    end
    return list
end

--- Every worthwhile action for ctx's window. `shortlist` (from Candidates.Shortlist, which
--- doesn't depend on the window) may be passed in to reuse across windows.
function Candidates.Generate(ctx, shortlist)
    local list = {}
    for _, e in ipairs(shortlist or Candidates.Shortlist(ctx)) do
        local c = Candidates.Evaluate(ctx, e.key, e.src, e.sink)
        if c then
            list[#list + 1] = c
        end
    end
    -- pairs() order is unspecified; sort so plans are deterministic.
    table.sort(list, function(a, b)
        if a.key ~= b.key then
            return a.key < b.key
        elseif a.src ~= b.src then
            return a.src < b.src
        end
        return a.sink < b.sink
    end)
    return list
end

return Candidates
