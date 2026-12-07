-- Market model for one item in one house: what buying costs, what selling fetches, and how
-- likely and how fast it sells. Pure Lua 5.1 (no WoW API) so tests/run.lua can run it.
-- The formulas are in docs/spec.md, "Planning engine".

local _, ns = ...
ns = ns or {}

local Market = {}
ns.Market = Market

-- Tunables. Values marked "unverified" are open questions in docs/spec.md.
Market.FLOOR_MV = 0.9 -- never post below 0.9 x market value
Market.UNDERCUT = 1 -- copper below the current lowest listing
-- Deposit per unit as a share of vendor sell price, by auction duration. Forever offers 8, 24
-- and 48 h (the post window's dropdown, 2 Dec 2026). Measured on the Alliance AH 2 Dec 2026
-- (C_AuctionHouse.CalculateCommodityDeposit, Iron Bar, vendor 2s: 10c / 40c / 120c).
-- Blackwater not yet measured; assumed the same.
Market.DEPOSIT_RATES = { [8] = 0.05, [24] = 0.20, [48] = 0.60 }
Market.POST_HOURS = 24 -- default auction duration
Market.SHORT_POST_HOURS = 8
-- Post for 8 h instead of 24 h when the units are expected to sell within this many days
-- (6 h: three quarters of the auction, leaving margin for a rough estimate). An 8 h post risks
-- a quarter of the 24 h deposit; 48 h is never cheaper per hour listed, so it is not used.
Market.SHORT_POST_MAX_DAYS = 0.25
-- Listings counted inside one window: a week of 8 h posts. Relists run on the post's own
-- length (7 Dec 2026: they ran on a 24 h clock, at most 3, so even Arcanite Bars, ~108 sold a
-- day, had a 27% chance of not selling within a week).
Market.MAX_POSTS = 21
Market.MARKET_SHARE = 0.25 -- most of an item's daily sales one plan may take
Market.SELL_SHARE = 0.5 -- share of buyers we expect to catch while we are the lowest listing
Market.RISK_WEIGHT = 0.5 -- price risk = weight x volatility x sqrt(days held) x price
Market.UNCERTAINTY_WEIGHT = 0.2 -- extra risk when sale-rate confidence is low

local function clamp(x, lo, hi)
    if x < lo then
        return lo
    elseif x > hi then
        return hi
    end
    return x
end
Market.clamp = clamp

--- Item id from an item key ("2589" or "19019:6654.1").
function Market.ItemId(key)
    return tonumber(string.match(key, "^(%d+)"))
end

--- Named view of an item row with safe defaults (nil when the house doesn't have the item).
--- `value` is what the planner prices sales against: the lower of the latest market value and
--- its 3-day hourly median (mvMed), so a sold-out market whose only listing is overpriced
--- can't fake a high price. Files from before format minor 1 have no p10/p25/mvMed; Depth then
--- assumes one unit at min and value is mv.
--- Long planner loops call this now and then. Inside a sliced build (Core's ns.BuildPlansSliced,
--- which sets ns.slice = { co, over }) it gives the frame back to the game once this frame's time
--- is used up (over() true), and the build carries on next frame; anywhere else (chat commands,
--- tests) it does nothing. WoW runs addon code on its main thread, so a long build otherwise
--- freezes the game (6 Dec 2026). Never call it inside a sort comparator: Lua 5.1 can't yield there.
--- The clock is read every Market.PAUSE_EVERY calls: a build passes tens of thousands of pauses,
--- and reading it at each tripled the build's time (measured with os.clock).
Market.PAUSE_EVERY = 16
function Market.Pause()
    local s = ns.slice
    if not s then
        return
    end
    s.n = (s.n or 0) + 1
    if s.n % Market.PAUSE_EVERY == 0 and coroutine.running() == s.co and s.over() then
        coroutine.yield()
    end
end

function Market.View(fieldIndex, house, key)
    local row = house and house.items[key]
    if not row then
        return nil
    end
    -- Called over 100,000 times per build: plain index lookups, no closure (6 Dec 2026). A field
    -- the file lacks has no index, and row[nil] is nil.
    local fi = fieldIndex
    local mv = row[fi.mv] or 0
    local med = fi.mvMed and row[fi.mvMed]
    return {
        key = key,
        mv = mv,
        value = (med and med > 0 and med < mv) and med or mv,
        min = row[fi.min] or 0,
        qty = row[fi.qty] or 0,
        soldPerDay = row[fi.soldPerDay] or 0,
        sellThru = row[fi.sellThru] or 0,
        trendPct = row[fi.trendPct] or 0,
        vol = row[fi.vol] or 0,
        conf = row[fi.conf] or 0,
        p10 = fi.p10 and row[fi.p10],
        p25 = fi.p25 and row[fi.p25],
    }
end

--- The cheap end of the order book as points { units, price }: the price of the marginal
--- unit after `units` have been bought. Built from min, p10 and p25 (10% and 25% of the
--- listed quantity); nothing past p25 is assumed to be buyable. Empty when nothing is listed.
function Market.Depth(it)
    if it.min <= 0 or it.qty <= 0 then
        return {}
    end
    local q = it.qty
    if not (it.p10 and it.p10 > 0 and it.p25 and it.p25 > 0) then
        return { { 0, it.min }, { 1, it.min } }
    end
    local u10 = math.min(q, math.max(1, 0.10 * q))
    local u25 = math.min(q, math.max(u10, 0.25 * q))
    local p10 = math.max(it.p10, it.min)
    local p25 = math.max(it.p25, p10)
    return { { 0, it.min }, { u10, p10 }, { u25, p25 } }
end

--- Units buyable with every unit at or below `price`.
function Market.UnitsAtOrBelow(depth, price)
    if #depth == 0 or price < depth[1][2] then
        return 0
    end
    for i = 2, #depth do
        local u0, p0 = depth[i - 1][1], depth[i - 1][2]
        local u1, p1 = depth[i][1], depth[i][2]
        if price < p1 then
            return u0 + (price - p0) / (p1 - p0) * (u1 - u0)
        end
    end
    return depth[#depth][1]
end

--- Price of the marginal unit after buying `units` (the next listing's price).
function Market.PriceAt(depth, units)
    if #depth == 0 then
        return nil
    end
    for i = 2, #depth do
        local u0, p0 = depth[i - 1][1], depth[i - 1][2]
        local u1, p1 = depth[i][1], depth[i][2]
        if units <= u1 then
            if u1 == u0 then
                return p1
            end
            return p0 + (p1 - p0) * (units - u0) / (u1 - u0)
        end
    end
    return depth[#depth][2]
end

--- Total copper to buy `units` from the cheapest listings up (area under the depth curve).
function Market.Cost(depth, units)
    local total, i = 0, 2
    while units > 0 and i <= #depth do
        local u0, p0 = depth[i - 1][1], depth[i - 1][2]
        local u1, p1 = depth[i][1], depth[i][2]
        local take = math.min(units, u1 - u0)
        if take > 0 then
            local pEnd = p0 + (p1 - p0) * take / (u1 - u0)
            total = total + (p0 + pEnd) / 2 * take
            units = units - take
        end
        i = i + 1
    end
    return math.ceil(total)
end

--- Posting price: undercut the lowest listing by one step, never below 0.9 x market value
--- and never above market value (`value`, see View). `lowest` defaults to the current minimum.
function Market.SellPrice(it, lowest)
    lowest = lowest or it.min
    local value = it.value or it.mv
    local floorPrice = math.floor(Market.FLOOR_MV * value)
    local p = value
    if lowest and lowest > 0 then
        p = math.min(lowest - Market.UNDERCUT, value)
    end
    return math.max(floorPrice, p)
end

--- Chance one unit sells within `days`, relisting after each expiry of a `hours`-long post
--- (default Market.POST_HOURS), plus the expected number of failed posts (each loses its
--- deposit) and of posts in total.
function Market.SellChance(it, days, hours)
    local st = clamp(it.sellThru, 0, 1)
    local n = clamp(math.floor(days * 24 / (hours or Market.POST_HOURS)), 1, Market.MAX_POSTS)
    local fail = 1 - st
    local failed, posts, f = 0, 0, 1
    for _ = 1, n do
        posts = posts + f
        f = f * fail
        failed = failed + f
    end
    return 1 - f, failed, posts
end

--- Deposit per unit per post, from the vendor sell price, for a post of `hours` (default 24).
function Market.Deposit(vendorSell, hours)
    return math.floor(Market.DEPOSIT_RATES[hours or Market.POST_HOURS] * (vendorSell or 0))
end

--- Auction duration for units expected to sell in `daysToSell`: 8 h for fast sellers, else 24 h.
function Market.PostHours(daysToSell)
    if daysToSell <= Market.SHORT_POST_MAX_DAYS then
        return Market.SHORT_POST_HOURS
    end
    return Market.POST_HOURS
end

--- Most units one plan should sell within `days` without moving the market: 25% of expected
--- sales, or a single unit when at least one sale is expected in the window. `scale` (default
--- 1) shrinks the share while sale data is learning (Market.LearningScale).
function Market.SellCap(it, days, scale)
    local expected = it.soldPerDay * days
    local cap = math.floor(Market.MARKET_SHARE * (scale or 1) * expected)
    if cap < 1 and expected >= 1 then
        cap = 1
    end
    return cap
end

Market.LEARNING_MIN_SCALE = 1 / 3

--- How much of the usual sell cap plans take while sale history is short (decided with the
--- user, 3 Dec 2026: plans bought 180-200 reagents on one day of data): a third of it under
--- two days of history, two thirds with two, all of it from `learningDays` (3) on.
function Market.LearningScale(historyDays, learningDays)
    if not (historyDays and learningDays and learningDays > 0) then
        return 1
    end
    return clamp(historyDays / learningDays, Market.LEARNING_MIN_SCALE, 1)
end

--- Expected days until `units` sell, between 6 hours and the window.
function Market.DaysToSell(it, units, days)
    if it.soldPerDay <= 0 then
        return days
    end
    return clamp(units / (Market.SELL_SHARE * it.soldPerDay), 0.25, days)
end

--- What one unit put up for sale is expected to bring, net: sold within the window (chance
--- `pSold`) at `price` after the house's `cut`; else still yours, worth what another window like
--- this one would bring (pSold x its market value after the cut) less its price risk, and never
--- less than a vendor pays; minus the deposits of failed posts. (7 Dec 2026, the user: an unsold
--- unit used to count at its vendor price, as if dumped, which cut an Arcanite transmute's
--- profit from about 11g to 3g. Valued at another window's chance, a unit in a thin market,
--- which rarely sells, is still worth little.)
function Market.NetPerUnit(it, price, cut, vendorSell, pSold, failedPosts, deposit, priceRisk)
    local kept = math.max(vendorSell or 0, pSold * it.value * (1 - cut) - (priceRisk or 0))
    return pSold * price * (1 - cut) + (1 - pSold) * kept - deposit * failedPosts
end

--- Risk per unit in copper: price swings over the days held, plus uncertainty in the sale data.
--- Also returns the two parts (price, data), for saying why an item is risky.
function Market.RiskPerUnit(it, price, pSold, daysHeld)
    local priceRisk = Market.RISK_WEIGHT * it.vol * math.sqrt(daysHeld) * price
    local dataRisk = Market.UNCERTAINTY_WEIGHT * (1 - clamp(it.conf, 0, 1)) * price * pSold
    return priceRisk + dataRisk, priceRisk, dataRisk
end

return Market
