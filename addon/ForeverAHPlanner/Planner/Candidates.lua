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
-- Copper after risk; smaller actions are not worth a step. The settings tab's "Minimum profit
-- per step" (opts.minProfit, default 5s) replaces it.
Candidates.MIN_PROFIT = 500
-- Workstations found in every city or carried (a campfire), SpellFocusObject ids: Anvil, Forge,
-- Cooking Fire. A recipe needing any other (Forever's camp workstations: Tanning Rack, Spinning
-- Wheel, Fermenter, ...; or a Moonwell, a Black Anvil) is left out when the settings tab says not
-- to craft at workstations (opts.stations == false).
Candidates.COMMON_STATIONS = { [1] = true, [3] = true, [4] = true }

--- Whether recipe `r` (Holdings.Recipe) needs a workstation other than the common ones (data
--- file minor 3; older files have no station and count as needing none).
function Candidates.NeedsStation(r)
    local station = r and r.station or 0
    return station ~= 0 and not Candidates.COMMON_STATIONS[station]
end
Candidates.MIN_CONF = 0.05 -- below this the sale-rate numbers are noise
-- Arbitrage out of a busier market: the destination's price may be at most this multiple of
-- the source's. A bigger, lasting gap against a liquid market means the destination's price
-- or sales aren't real (troll listings, cancel-and-relist counted as sales). Seen on 2 Dec 2026:
-- Gold Bar 12s on Alliance (700 sold/day) vs 2g 10s on Blackwater (7 listed).
Candidates.ARB_MAX_RATIO = 3
Candidates.BUY_MINUTES = 1
Candidates.POST_MINUTES = 0.5
Candidates.VENDOR_MINUTES = 0.5

Candidates.CRAFT_SETUP_MINUTES = 1 -- open the profession window, pick the recipe
Candidates.CRAFT_MINUTES = 0.1 -- per cast, when the game doesn't say (Candidates.CastMinutes)
Candidates.CRAFT_MAX = 200 -- most casts one action plans
Candidates.MAX_BUY_STRETCH = 2 -- a reagent's max buy price is at most twice its planned marginal price
Candidates.DAY = 86400
-- A cooldown cast needs this long left in the window to sell what it makes (DaysToSell's floor).
Candidates.LAST_CAST_MARGIN = 0.25 * 86400
Candidates.SESSION_MINUTES = 60 -- one play session a day, when opts.sessionMinutes isn't given
-- Gold from an AH sale reaches your mailbox an hour after the sale (the user, 3 Dec 2026).
Candidates.MAIL_DAYS = 1 / 24

--- When the `k`th cast (0 = the first) of a recipe with cooldown `cooldown` happens, in seconds
--- from now: the same model as Candidates.CooldownCasts (each time it's ready for a day or
--- more; within one session a day for a shorter one).
function Candidates.CastAt(cooldown, wait, k, sessionMinutes)
    wait = wait or 0
    if cooldown >= Candidates.DAY then
        return wait + k * cooldown
    end
    local perSession = 1 + math.floor((sessionMinutes or Candidates.SESSION_MINUTES) * 60 / cooldown)
    return wait + math.floor(k / perSession) * Candidates.DAY + (k % perSession) * cooldown
end

--- Days from now until an action's gold is in hand: the last unit made (`madeDays`, crafts),
--- then sold (`c.days`), then for an AH sale an hour in the mail. A vendor pays at once.
local function goldDays(c, madeDays)
    return (madeDays or 0) + (c.days or 0) + (c.sink == "vendor" and 0 or Candidates.MAIL_DAYS)
end

--- How many times a recipe with cooldown `cooldown` (seconds) can be cast within `days`, first
--- `wait` seconds from now (0: ready). A cooldown of a day or more is cast each time it comes
--- ready (the addon reminds you), as long as the cast leaves 6 h to sell what it makes. A
--- shorter one (Iron to Gold, 1 h) is cast while you play: one session a day of
--- `sessionMinutes`, a cast at its start and one each time the cooldown ends within it.
function Candidates.CooldownCasts(cooldown, wait, days, sessionMinutes)
    local window = days * Candidates.DAY
    wait = wait or 0
    if wait > window - Candidates.LAST_CAST_MARGIN then
        return 0
    end
    if cooldown >= Candidates.DAY then
        return 1 + math.floor((window - Candidates.LAST_CAST_MARGIN - wait) / cooldown)
    end
    local perSession = 1 + math.floor((sessionMinutes or Candidates.SESSION_MINUTES) * 60 / cooldown)
    return math.max(1, math.floor(days)) * perSession
end

--- Planning context: the houses a character trades on and the market data behind them.
--- own / neutral are house tables from DataFile.HousesFor; neutral may be nil. `opts` (2c):
--- held (Holdings.Merge), reserve ({ [key] = units the followed plan already sells }), known
--- (recipe spell ids), ready ({ [spellId] = false } for recipes on cooldown, wait unknown),
--- professions ({ [skillLine] = rank } for professions whose known recipes were read: 2d part 2),
--- trainers ({ [spellId] = { cost, level } } recorded at trainers: 2d part 2), rankCosts
--- ({ [skillLine] = { [tier] = copper } } recorded at trainers), playerLevel and faction (ranks),
--- readyAt ({ [spellId] = time } for recipes on cooldown) with now, sessionMinutes (cooldown
--- casts), castSeconds (function: a recipe's cast time in seconds, or nil),
--- historyDays and learningDays (the sell cap shrinks while learning), skip (buys left
--- out), minProfit (copper after risk an action must make; default MIN_PROFIT), stations (false:
--- leave out recipes that need an uncommon workstation, Candidates.NeedsStation), merchants
--- (recorded merchants, places.merchant: recipe items they sell), standings ({ [faction id] =
--- standing, 0 Hated .. 7 Exalted }: reputation recipe sources ask for) and tools (Holdings.Tools:
--- items in your bags and bank, whatever the settings say; nil: tools aren't checked).
function Candidates.Context(data, own, neutral, days, opts)
    opts = opts or {}
    local houses = { own = own }
    if neutral and neutral ~= own then
        houses.neutral = neutral
    end
    -- What you hold, free to plan: all units (crafting reagents) and those sellable as they are.
    local pool = {}
    for key, e in pairs(opts.held or {}) do
        local reserved = opts.reserve and opts.reserve[key] or 0
        local all = math.max(0, e.n - reserved)
        if all > 0 then
            pool[key] = { all = all, sell = math.max(0, math.min(all, ns.Holdings.Sellable(e, ns.Holdings.Crafted(data, key)) - reserved)) }
        end
    end
    return {
        data = data,
        fields = ns.DataFile.FieldIndex(data),
        houses = houses,
        days = days,
        held = opts.held or {},
        pool = pool,
        known = opts.known or {},
        ready = opts.ready or {},
        readyAt = opts.readyAt or {},
        vendorPrice = opts.vendorPrice,
        now = opts.now or 0,
        sessionMinutes = opts.sessionMinutes,
        castSeconds = opts.castSeconds,
        professions = opts.professions or {},
        professionMax = opts.professionMax or {},
        trainers = opts.trainers or {},
        rankCosts = opts.rankCosts or {},
        playerLevel = opts.playerLevel,
        faction = opts.faction,
        capScale = ns.Market.LearningScale(opts.historyDays, opts.learningDays),
        skip = opts.skip or {},
        minProfit = opts.minProfit or Candidates.MIN_PROFIT,
        stations = opts.stations ~= false,
        -- What you hold that serves as a tool ({ [itemId] = place }, Holdings.Tools); nil: not
        -- known, tools aren't checked.
        tools = opts.tools,
        merchants = opts.merchants or {},
        standings = opts.standings or {},
    }
end

--- Minutes one cast of recipe `spellId` takes, from the game (23 Dec 2026, the user: "your time"
--- seemed to leave crafting out. Every cast counted 6 s; on Forever half of Blacksmithing's take 25 s
--- or more and half of Tailoring's 45 s, up to 60).
function Candidates.CastMinutes(ctx, spellId)
    local seconds = ctx.castSeconds and ctx.castSeconds(spellId)
    return seconds and seconds > 0 and seconds / 60 or Candidates.CRAFT_MINUTES
end

--- Whether you hold a tool (`items`: the items that serve as it, a recipe's `tools` entry) in
--- your bags, bank or warband bank (ctx.tools, Holdings.Tools).
function Candidates.HasTool(ctx, items)
    for _, id in ipairs(items) do
        if ctx.tools[id] then
            return true
        end
    end
    return false
end

--- The tools recipe `r` needs (data file minor 5: Runed Silver Rod, Blacksmith Hammer, ...) that
--- you don't hold, as its `tools` entries, or nil when none (or when ctx doesn't know what you
--- hold). 17 Dec 2026, the user: leveling planned Enchant Bracer - Lesser Stamina with no Runed
--- Silver Rod, and no step to make one.
function Candidates.MissingTools(ctx, r)
    if not ctx.tools then
        return nil
    end
    local missing
    for _, items in ipairs(r and r.tools or {}) do
        if not Candidates.HasTool(ctx, items) then
            missing = missing or {}
            missing[#missing + 1] = items
        end
    end
    return missing
end

--- Whether recipe `r` can be crafted under ctx's settings (the workstation setting) and with the
--- tools you hold; `anyTools`: whatever tools it needs (leveling plans getting them first).
function Candidates.Craftable(ctx, r, anyTools)
    if not ctx.stations and Candidates.NeedsStation(r) then
        return false
    end
    return anyTools or Candidates.MissingTools(ctx, r) == nil
end

--- Seconds until recipe `spellId` is off cooldown (0: ready), or nil when it is on cooldown
--- for an unknown time.
local function waitFor(ctx, spellId)
    if ctx.ready[spellId] == false then
        return nil
    end
    local at = ctx.readyAt[spellId]
    return at and math.max(0, at - ctx.now) or 0
end

--- What a vendor pays for one `itemId`: the game client's price when it has one (ctx.vendorPrice,
--- Compat.ItemSellPrice; the data file's, from Blizzard's API, is wrong for some Forever items:
--- 8 Dec 2026, Bottled Screams at 2g 50s there, 50s in game), else the data file's. The client
--- is asked only about items whose data-file price is above 0; `load` lets it fetch an item it
--- hasn't loaded (only for items a plan might buy to vendor: a few, not every flip).
local function vendorSellOf(ctx, itemId, load)
    local s = ctx.data.static[tostring(itemId)]
    local price = s and s.vendorSell or 0
    if price > 0 and ctx.vendorPrice then
        price = ctx.vendorPrice(itemId, load) or price
    end
    return price
end
Candidates.VendorSell = vendorSellOf

--- The most units, at most `units`, to buy from `depth` (Market.Depth) when every one of them
--- might cost the step's max price, and that max price. Each unit nets `net` (copper, after
--- risk); `limit` is the per-unit max price (with the flip's margin kept back), at least the
--- `units`th unit's price. At the max price the step must still make `minProfit` (the settings
--- tab's minimum profit per step), so the max price is at most net - minProfit / u, and it must
--- reach the u-th unit's price for the planned units to be buyable. Returns 0 when no quantity
--- does. (13 Dec 2026, the user: the minimum profit per step should hold at the max price.)
function Candidates.UnitsAtWorst(depth, units, net, limit, minProfit)
    local Market = ns.Market
    units = math.floor(units)
    local function maxAt(u)
        return math.floor(math.min(limit, net - minProfit / u))
    end
    local function ok(u)
        return maxAt(u) >= Market.PriceAt(depth, u)
    end
    if units < 1 then
        return 0
    end
    if ok(units) then
        return units, maxAt(units)
    end
    -- net - minProfit / u - price(u) is concave along each straight piece of the depth curve
    -- (Market.Depth: up to two), rising to a peak and falling after it. From the right, on each
    -- piece: when it fails at the piece's end, the last u that holds is between the peak and the
    -- end (none when it fails at the peak too).
    for i = #depth, 2, -1 do
        local u0, p0 = depth[i - 1][1], depth[i - 1][2]
        local u1, p1 = depth[i][1], depth[i][2]
        local lo, hi = math.max(1, math.ceil(u0)), math.min(units, math.floor(u1))
        if hi >= lo then
            if ok(hi) then
                return hi, maxAt(hi)
            end
            local slope = u1 > u0 and (p1 - p0) / (u1 - u0) or 0
            if slope > 0 then
                -- Its peak, where minProfit / u^2 = slope; rising up to there.
                local peak = math.max(lo, math.min(hi, math.floor(math.sqrt(minProfit / slope))))
                local good
                for u = peak, math.min(hi, peak + 1) do
                    if ok(u) then
                        good = u
                    end
                end
                if good then
                    local bad = hi -- ok(good), not ok(bad): halve the gap
                    while bad - good > 1 do
                        local mid = math.floor((good + bad) / 2)
                        if ok(mid) then
                            good = mid
                        else
                            bad = mid
                        end
                    end
                    return good, maxAt(good)
                end
            end
        end
    end
    return 0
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
        units, c.maxBuy = Candidates.UnitsAtWorst(depth, units, vendorSell, c.maxBuy, ctx.minProfit)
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
        local cap = Market.SellCap(dst, days, ctx.capScale)
        if maxQty then
            cap = math.min(cap, maxQty)
        end
        if cap < 1 then
            return nil
        end
        local cut = ctx.houses[sink].cut or 0
        -- Duration: 8 h when the units should sell within 6 h, else 24 h (Market.PostHours);
        -- relists run on it. Sized first on the whole sell cap, then settled on the units bought.
        local function sale(price, daysHeld)
            local hours = Market.PostHours(daysHeld)
            local deposit = Market.Deposit(vendorSell, hours)
            local pSold, failedPosts, posts = Market.SellChance(dst, days, hours)
            local risk, priceRisk = Market.RiskPerUnit(dst, price, pSold, daysHeld)
            return { net = Market.NetPerUnit(dst, price, cut, vendorSell, pSold, failedPosts, deposit, priceRisk),
                risk = risk, priceRisk = priceRisk, pSold = pSold, failedPosts = failedPosts, posts = posts,
                hours = hours, deposit = deposit }
        end

        -- Size the buy against the price before our purchase (worst case), then price the sale
        -- against what is left: buying the cheap end only raises the lowest listing.
        local price0 = Market.SellPrice(dst)
        local s0 = sale(price0, Market.DaysToSell(dst, cap, days))
        c.maxBuy = math.floor((s0.net - s0.risk) / (1 + Candidates.AH_MARGIN))
        if src ~= sink then
            -- Buy the cheap end only: never pay more than the source house's own market value.
            c.maxBuy = math.min(c.maxBuy, it.value)
        end
        local units = math.min(cap, math.floor(Market.UnitsAtOrBelow(depth, c.maxBuy)))
        -- s0 is the worst case for the sale too (the price before our buy, the whole cap to sell).
        units, c.maxBuy = Candidates.UnitsAtWorst(depth, units, s0.net - s0.risk, c.maxBuy, ctx.minProfit)
        if units < 1 then
            return nil
        end
        local price = price0
        if src == sink then
            price = math.max(price0, Market.SellPrice(dst, Market.PriceAt(depth, units)))
        end
        local daysHeld = Market.DaysToSell(dst, units, days)
        local s1 = sale(price, daysHeld) -- fewer units than the cap may sell fast enough for 8 h

        c.kind = src == sink and "flip" or "arbitrage"
        c.qty = units
        c.cost = Market.Cost(depth, units)
        c.sellPrice = price
        c.pSold = s1.pSold
        c.revenue = math.floor(units * (s1.net + s1.deposit * s1.failedPosts))
        c.deposit = s1.deposit
        c.postHours = s1.hours
        c.risk = math.floor(units * s1.risk)
        c.priceRisk = math.floor(units * s1.priceRisk) -- the part from price swings; the rest is data
        c.capital = c.cost + units * s1.deposit
        c.days = daysHeld
        c.minutes = Candidates.BUY_MINUTES + Candidates.POST_MINUTES * s1.posts
        c.conf, c.vol, c.sellThru, c.soldPerDay = dst.conf, dst.vol, dst.sellThru, dst.soldPerDay
        c.value = dst.value -- the sink's market value, for the live post check
        -- Lowest price worth posting at: below this the sale no longer covers what we paid.
        c.minSell = math.ceil(c.cost / units / (1 - cut))
        c.depositLoss = math.floor(units * s1.deposit * s1.failedPosts)
    end

    c.depositLoss = c.depositLoss or 0
    c.profit = c.revenue - c.depositLoss - c.cost
    c.avgBuy = c.cost / c.qty
    c.goldDays = goldDays(c)
    if c.profit - c.risk < ctx.minProfit then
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
        -- The data file's price first: the client is asked only about items listed below it.
        local s = ctx.data.static[tostring(it.itemId)]
        if not (s and (s.vendorSell or 0) > 0 and it.min < s.vendorSell) then
            return false
        end
        return it.min < vendorSellOf(ctx, it.itemId, true)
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

-- The last shortlist and what it was made from. It depends only on the market data (the data
-- file and the houses, scans laid over them), not on your gold, holdings or settings, so a
-- Replan on the same data reuses it: about half of building the plans (6 Dec 2026). House
-- tables are never changed in place (a scan makes a new one), so their identity is the key.
local shortlistOf = {}

--- Every (key, src, sink) that passes the window-independent checks: a few dozen of ~20,000
--- items. Plans evaluate several windows; scanning every item once instead of once per window
--- is what keeps opening the plan window from freezing the game. Reused while ctx's data and
--- houses are the same tables (callers must not change the entries).
function Candidates.Shortlist(ctx)
    local c = shortlistOf
    if c.list and c.data == ctx.data and c.own == ctx.houses.own and c.neutral == ctx.houses.neutral then
        return c.list
    end
    local list = Candidates.ScanShortlist(ctx)
    shortlistOf = { data = ctx.data, own = ctx.houses.own, neutral = ctx.houses.neutral, list = list }
    return list
end

--- Candidates.Shortlist without the reuse: every item checked.
function Candidates.ScanShortlist(ctx)
    local Market = ns.Market
    local keys = {}
    for _, house in pairs(ctx.houses) do
        for key in pairs(house.items) do
            keys[key] = true
        end
    end
    local list = {}
    for key in pairs(keys) do
        Market.Pause()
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
        ns.Market.Pause()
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

-- Selling what you hold and what you craft (2c). Both price the sale like a flip's: undercut
-- the lowest listing within [0.9 x value, value], relist up to three times, deposits lost on
-- failed posts, unsold units worth their vendor price, risk from volatility and confidence.

local function vendorBuyOf(ctx, itemId)
    local s = ctx.data.static[tostring(itemId)]
    return s and s.vendorBuy or 0
end

--- The sale side of selling `key` at `sink` within `days` (default ctx's window), before a
--- quantity is chosen, or nil when it doesn't sell there.
local function sellSide(ctx, key, sink, days)
    local Market = ns.Market
    days = days or ctx.days
    local vendorSell = vendorSellOf(ctx, Market.ItemId(key))
    if sink == "vendor" then
        if vendorSell <= 0 then
            return nil
        end
        return { sink = sink, vendorSell = vendorSell, cap = math.huge, cut = 0, price = vendorSell, days = days }
    end
    local house = ctx.houses[sink]
    local dst = house and Market.View(ctx.fields, house, key)
    if not dst or dst.value <= 0 or dst.soldPerDay <= 0 or dst.sellThru <= 0 or dst.conf < Candidates.MIN_CONF then
        return nil
    end
    return { sink = sink, dst = dst, vendorSell = vendorSell, cap = Market.SellCap(dst, ctx.days, ctx.capScale),
        cut = house.cut or 0, price = Market.SellPrice(dst), days = days }
end

--- Per unit, selling `units` through `s`: net (after the cut, lost deposits, unsold units at
--- vendor value), risk and its price part, days held, post hours, deposit.
local function perUnit(ctx, s, units)
    if s.sink == "vendor" then
        return { net = s.vendorSell, risk = 0, priceRisk = 0, days = 0, deposit = 0 }
    end
    local Market = ns.Market
    local daysHeld = Market.DaysToSell(s.dst, units, s.days or ctx.days)
    local hours = Market.PostHours(daysHeld)
    local deposit = Market.Deposit(s.vendorSell, hours)
    -- Relists run on the post's own length (Market.SellChance).
    local pSold, failedPosts, posts = Market.SellChance(s.dst, s.days or ctx.days, hours)
    local risk, priceRisk = Market.RiskPerUnit(s.dst, s.price, pSold, daysHeld)
    local net = Market.NetPerUnit(s.dst, s.price, s.cut, s.vendorSell, pSold, failedPosts, deposit, priceRisk)
    return { net = net, risk = risk, priceRisk = priceRisk, days = daysHeld, hours = hours, deposit = deposit,
        pSold = pSold, failedPosts = failedPosts, posts = posts }
end

--- Fill candidate `c`'s sale fields for `units` sold through `s`.
local function settleSale(c, ctx, s, units)
    local u = perUnit(ctx, s, units)
    c.sink, c.qty, c.sellPrice, c.vendorSell = s.sink, units, s.price, s.vendorSell
    c.neutral = s.sink == "neutral"
    if s.sink == "vendor" then
        c.pSold, c.revenue, c.deposit, c.depositLoss = 1, units * s.vendorSell, 0, 0
        c.risk, c.priceRisk, c.days = 0, 0, 0
        c.conf, c.vol, c.sellThru = 1, 0, 1
        c.sellMinutes = Candidates.VENDOR_MINUTES
        return
    end
    c.pSold = u.pSold
    c.revenue = math.floor(units * (u.net + u.deposit * u.failedPosts))
    c.deposit, c.postHours = u.deposit, u.hours
    c.depositLoss = math.floor(units * u.deposit * u.failedPosts)
    c.risk = math.floor(units * u.risk)
    c.priceRisk = math.floor(units * u.priceRisk)
    c.days = u.days
    c.conf, c.vol, c.sellThru, c.soldPerDay = s.dst.conf, s.dst.vol, s.dst.sellThru, s.dst.soldPerDay
    c.value = s.dst.value
    c.sellMinutes = Candidates.POST_MINUTES * u.posts
end

--- Sell units of `key` you hold at `sink` ("own", "neutral", "vendor"): trade goods and
--- consumables only (Holdings.Sellable), up to `maxQty`. `pool` is what is still free to plan
--- (default ctx.pool). Costs nothing to buy, so the profit is the gold it brings in. Returns a
--- candidate (kind "held", src "held") or nil.
function Candidates.EvaluateHeld(ctx, key, sink, maxQty, pool)
    pool = pool or ctx.pool
    local free = pool[key] and pool[key].sell or 0
    local s = free >= 1 and sellSide(ctx, key, sink)
    if not s then
        return nil
    end
    local units = math.floor(math.min(free, s.cap, maxQty or math.huge))
    if units < 1 then
        return nil
    end
    local c = { kind = "held", key = key, itemId = ns.Market.ItemId(key), src = "held", cost = 0, avgBuy = 0,
        uses = { [key] = units } }
    settleSale(c, ctx, s, units)
    c.capital = units * c.deposit
    c.minutes = c.sellMinutes
    c.profit = c.revenue - c.depositLoss
    c.goldDays = goldDays(c)
    if sink ~= "vendor" then
        -- Below this a vendor pays more than the sale brings in.
        c.minSell = math.ceil(c.vendorSell / (1 - s.cut))
    end
    if c.profit - c.risk < ctx.minProfit then
        return nil
    end
    return c
end

--- Craft recipe `spellId` (a known one; the data file's recipes are keyed by spell id) and sell
--- what it makes at `sink`, at most `maxCrafts` casts. Reagents come from what you hold first,
--- then a vendor (static vendorBuy, e.g. vials), then the cheap end of your faction AH. `state`
--- = { pool, taken } is what's still free while a plan is being packed: held units, and units of
--- each item already bought on your AH (a craft buys above them). Casts are added while one more
--- pays for its reagents with a flip's margin to spare (AH_MARGIN, or VENDOR_MARGIN sold to a
--- vendor), counting held reagents at what they'd sell for (the opportunity cost) so a craft
--- never wastes what you hold. A recipe with a cooldown is cast as often as
--- it comes ready within the window (Candidates.CooldownCasts), its first cast waiting for a
--- running cooldown; what later casts make has less of the window left to sell, so the sale is
--- priced over the window left at the middle cast. Every AH reagent unit might cost its max
--- price: the craft must still make ctx.minProfit then, and pay `fixed` (copper spent once, the
--- recipe when learning it; c.stretch is the factor its max price may be over it), else casts
--- are dropped until it does. Returns a candidate (kind "craft", src "craft") or nil.
function Candidates.EvaluateCraft(ctx, spellId, sink, maxCrafts, state, fixed)
    local Market = ns.Market
    local r = ns.Holdings.Recipe(ctx.data, spellId)
    if not r or (r.item or 0) <= 0 or (r.qty or 0) <= 0 or not Candidates.Craftable(ctx, r) then
        return nil
    end
    local key = tostring(r.item)
    local cooldown = (r.cooldown or 0) > 0 and r.cooldown or nil
    local casts, wait, sellDays
    if cooldown then
        wait = waitFor(ctx, spellId)
        casts = wait and Candidates.CooldownCasts(cooldown, wait, ctx.days, ctx.sessionMinutes) or 0
        if casts < 1 then
            return nil
        end
        -- What later casts make has less time to sell: price the sale from the middle cast.
        local middle = (Candidates.CastAt(cooldown, wait, 0, ctx.sessionMinutes)
            + Candidates.CastAt(cooldown, wait, casts - 1, ctx.sessionMinutes)) / 2
        sellDays = math.max(Candidates.LAST_CAST_MARGIN, ctx.days * Candidates.DAY - middle) / Candidates.DAY
    end
    local s = sellSide(ctx, key, sink, sellDays)
    if not s then
        return nil
    end
    local pool = state and state.pool or ctx.pool
    local taken = state and state.taken or {}
    local maxN = math.floor(math.min(s.cap, Candidates.CRAFT_MAX * r.qty) / r.qty)
    if casts then
        maxN = math.min(maxN, casts)
    end
    maxN = math.min(maxN, maxCrafts or math.huge)
    if maxN < 1 then
        return nil
    end

    local own = ctx.houses.own
    local reagents = {}
    for rk, per in pairs(r.reagents or {}) do
        local id = Market.ItemId(rk)
        local it = Market.View(ctx.fields, own, rk)
        local depth = (it and not ctx.skip[rk .. "@own"]) and Market.Depth(it) or {}
        reagents[#reagents + 1] = { key = rk, itemId = id, per = per, held = 0, vendor = 0, ah = 0, ahCost = 0,
            free = pool[rk] and pool[rk].all or 0, vendorBuy = vendorBuyOf(ctx, id), depth = depth,
            offset = taken[rk] or 0, depthUnits = #depth > 0 and depth[#depth][1] or 0,
            -- What a held unit would bring if sold instead: its value after the cut, else vendor.
            opp = it and math.floor(it.value * (1 - (own.cut or 0))) or vendorSellOf(ctx, id) }
    end
    if #reagents == 0 then
        return nil
    end
    table.sort(reagents, function(a, b) return a.key < b.key end)

    -- Add casts while one more pays for itself (its output's risk-adjusted net beats the gold
    -- and held value its reagents take, by a flip's margin).
    local margin = sink == "vendor" and Candidates.VENDOR_MARGIN or Candidates.AH_MARGIN
    local n = 0
    local added = {} -- each cast added: { take, net, spend, opp }
    while n < maxN do
        local take, spend, opp = {}, 0, 0
        for i, g in ipairs(reagents) do
            local need = g.per
            local h = math.max(0, math.min(need, g.free - g.held))
            local rest = need - h
            local v, a, aCost = 0, 0, 0
            if rest > 0 and g.vendorBuy > 0 then
                v, rest = rest, 0
            end
            if rest > 0 then
                local from = g.offset + g.ah
                if from + rest > g.depthUnits then
                    take = nil
                    break
                end
                a = rest
                aCost = Market.Cost(g.depth, from + rest) - Market.Cost(g.depth, from)
            end
            take[i] = { h, v, a, aCost }
            spend = spend + v * g.vendorBuy + aCost
            opp = opp + h * g.opp
        end
        if not take then
            break
        end
        local u = perUnit(ctx, s, math.max(1, math.floor((n + 1) * r.qty)))
        local net = r.qty * (u.net - u.risk)
        if net <= (spend + opp) * (1 + margin) then
            break
        end
        n = n + 1
        added[n] = { take = take, net = net, spend = spend, opp = opp }
        for i, g in ipairs(reagents) do
            g.held, g.vendor, g.ah = g.held + take[i][1], g.vendor + take[i][2], g.ah + take[i][3]
            g.ahCost = g.ahCost + take[i][4]
        end
    end
    -- Every AH unit at the price of the last one bought (the least a max price can be): the
    -- craft must still make ctx.minProfit and pay `fixed`. Drop casts from the end until it does.
    -- `allowed` is what the AH reagents (and `fixed`) may cost together; `marginal` what they
    -- cost at that price.
    fixed = fixed or 0
    local allowed, marginal
    while n >= 1 do
        local sale = {}
        settleSale(sale, ctx, s, math.max(1, math.floor(n * r.qty)))
        local other = 0
        marginal = 0
        for _, g in ipairs(reagents) do
            other = other + g.vendor * g.vendorBuy + g.held * g.opp
            if g.ah > 0 then
                g.last = math.ceil(Market.PriceAt(g.depth, g.offset + g.ah))
                marginal = marginal + g.ah * g.last
            end
        end
        allowed = sale.revenue - sale.depositLoss - sale.risk - other - ctx.minProfit
        if math.floor(n * r.qty) >= 1 and marginal + fixed <= allowed then
            break
        end
        local take = added[n].take
        for i, g in ipairs(reagents) do
            g.held, g.vendor, g.ah = g.held - take[i][1], g.vendor - take[i][2], g.ah - take[i][3]
            g.ahCost = g.ahCost - take[i][4]
        end
        n = n - 1
    end
    local units = math.floor(n * r.qty)
    if n < 1 or units < 1 then
        return nil
    end

    local c = { kind = "craft", key = key, itemId = r.item, src = "craft", spellId = spellId, crafts = n,
        perCraft = r.qty, cooldown = cooldown, cdCategory = cooldown and r.cdCategory or nil,
        readyIn = (wait or 0) > 0 and wait or nil, reagents = {}, uses = {}, takes = {} }
    settleSale(c, ctx, s, units)
    local cost, opp, ahCost, ahBuys, vendorBuys = 0, 0, 0, 0, 0
    for _, g in ipairs(reagents) do
        cost = cost + g.vendor * g.vendorBuy + g.ahCost
        opp = opp + g.held * g.opp
        ahCost = ahCost + g.ahCost
        if g.held > 0 then
            c.uses[g.key] = g.held
        end
        if g.ah > 0 then
            c.takes[g.key] = g.ah
            ahBuys = ahBuys + 1
        end
        if g.vendor > 0 then
            vendorBuys = 1
        end
    end
    c.cost, c.opp = cost, opp
    -- The last cast's time: what it makes is sold after it (3 Dec 2026: 14 Gold Bars cast over
    -- 7 days counted as sold within 6 h).
    c.madeDays = cooldown and Candidates.CastAt(cooldown, wait, n - 1, ctx.sessionMinutes) / Candidates.DAY or 0
    c.goldDays = goldDays(c, c.madeDays)
    c.capital = cost + units * c.deposit
    c.profit = c.revenue - c.depositLoss - cost
    c.avgBuy = cost / units
    if c.profit - c.risk - opp < ctx.minProfit then
        return nil
    end
    -- Each AH reagent's max price: its last unit's price stretched by the craft's room, so that
    -- with every unit (and `fixed`, by the same factor) at its max price the craft still makes
    -- ctx.minProfit; never more than twice that price, nor more than the last cast can pay (with
    -- reagents at their max prices it must still pay, the margin to spare). (13 Dec 2026, the
    -- user: Silk Cloth "up to 2s 49c" for Heavy Silk Bandages a vendor buys at 4s, 2 Silk each.
    -- The craft's profit came from the cheap units; the last ones, at 2s, only broke even.)
    -- (The room over that price is shared with 10% kept back, as for flips.)
    c.stretch = 1 + (allowed - marginal - fixed) / math.max(marginal + fixed, 1) / (1 + Candidates.AH_MARGIN)
    local last = added[n]
    local lastAh = 0
    for i in ipairs(reagents) do
        lastAh = lastAh + last.take[i][4]
    end
    -- What the last cast's AH reagents may cost together.
    local lastBudget = last.net / (1 + margin) - (last.spend - lastAh) - last.opp
    for i, g in ipairs(reagents) do
        local entry = { key = g.key, itemId = g.itemId, need = g.per * n, held = g.held, vendor = g.vendor,
            ah = g.ah, ahCost = g.ahCost, vendorBuy = g.vendorBuy }
        if g.ah > 0 then
            local a, aCost = last.take[i][3], last.take[i][4]
            -- Not bought for the last cast (held units covered it): no more than planned.
            local castCap = g.last
            if a > 0 and lastAh > 0 then
                castCap = lastBudget * aCost / lastAh / a
            end
            entry.maxBuy = math.max(g.last, math.floor(math.min(Candidates.MAX_BUY_STRETCH * g.last,
                g.last * c.stretch, castCap)))
        end
        c.reagents[#c.reagents + 1] = entry
    end
    -- A cooldown recipe is cast at separate times: the window is opened for each cast.
    c.castMinutes = Candidates.CastMinutes(ctx, spellId)
    c.minutes = Candidates.CRAFT_SETUP_MINUTES * (cooldown and n or 1) + c.castMinutes * n
        + Candidates.BUY_MINUTES * (ahBuys + vendorBuys) + c.sellMinutes
    -- Of those, the minutes on later days: casts that aren't ready within today's session, each
    -- with its post (Deadline budgets today's session only; the user, 7 Dec 2026).
    if cooldown then
        local session = (ctx.sessionMinutes or Candidates.SESSION_MINUTES) * 60
        local later = 0
        for k = 0, n - 1 do
            if Candidates.CastAt(cooldown, wait, k, ctx.sessionMinutes) >= session then
                later = later + 1
            end
        end
        local each = Candidates.CRAFT_SETUP_MINUTES + c.castMinutes
            + (sink == "vendor" and Candidates.VENDOR_MINUTES or Candidates.POST_MINUTES)
        c.laterCasts, c.laterMinutes = later, math.min(later * each, c.minutes)
    end
    if sink ~= "vendor" then
        -- Break-even per unit: reagents bought plus held reagents at their value, after the cut;
        -- and never below the vendor price.
        c.minSell = math.max(math.ceil((cost + opp) / units / (1 - s.cut)), math.ceil(c.vendorSell / (1 - s.cut)))
    end
    return c
end

-- Investments (2d part 2): recipes you could learn from a recipe item on your faction AH.
Candidates.LEARN_MINUTES = 0.5 -- take the recipe from the mailbox and use it
Candidates.RECIPE_STRETCH = 2 -- the most to pay for a recipe: twice its lowest listing

--- Every way this character could learn each recipe it doesn't know: { [spellId] = { entries,
--- cheapest first } }, at any skill (Candidates.BestSource picks one a skill allows). An entry:
--- { spellId, skillLine, level, price, how, trainer (how == "trainer"), key and itemId (its
--- recipe item: held, AH or vendor), npc and zone (a named NPC: a vendor, or the one trainer of
--- several that teaches it), recorded (the price was seen in game), listed (a list price from the
--- data file's recipe sources), limited (limited stock), held (where a held recipe item is:
--- "bags", "bank", ...) }. `how`: "held" (a recipe item you have: free), "ah" (on your
--- faction's AH), "trainer" (one you recorded, or the data file's list price), "vendor" (one you
--- recorded selling it, or one of your faction the data file names). Left out: sources needing a
--- reputation you don't have, a specialization, Merchant's Favor, or a trainer that's only a guess.
function Candidates.LearnSources(ctx)
    if ctx.learnSources then
        return ctx.learnSources -- once per context: Leveling asks per profession
    end
    local H, Market, Sources = ns.Holdings, ns.Market, ns.Sources
    local data = ctx.data
    local all = {}
    ctx.learnSources = all
    local function offer(spellId, e)
        if not spellId or ctx.known[spellId] then
            return
        end
        local r = H.Recipe(data, spellId)
        if not r then
            return
        end
        e.spellId, e.skillLine = spellId, r.skillLine
        e.trainer = e.how == "trainer" or nil
        all[spellId] = all[spellId] or {}
        table.insert(all[spellId], e)
    end
    for itemKey, row in pairs(data.recipeItems or {}) do
        local spellId, level = row[1], row[2]
        local held = ctx.held[itemKey]
        if held and (held.n or 0) > 0 then
            local where = "bags"
            for _, place in ipairs(H.PLACES) do
                if (held[place] or 0) > 0 then
                    where = place
                    break
                end
            end
            offer(spellId, { how = "held", price = 0, level = level, key = itemKey, itemId = tonumber(itemKey),
                recorded = true, held = where })
        end
        if not ctx.skip[itemKey .. "@own"] then
            local it = Market.View(ctx.fields, ctx.houses.own, itemKey)
            if it and it.min > 0 and it.qty > 0 then
                offer(spellId, { how = "ah", price = it.min, level = level, key = itemKey, itemId = Market.ItemId(itemKey),
                    recorded = true })
            end
        end
    end
    for spellId, t in pairs(ctx.trainers) do
        offer(spellId, { how = "trainer", price = t.cost, level = t.level, recorded = true })
    end
    for _, m in ipairs(ctx.merchants) do
        for itemId, price in pairs(m.items or {}) do
            local row = data.recipeItems and data.recipeItems[tostring(itemId)]
            if row and price > 0 then
                offer(row[1], { how = "vendor", price = price, level = row[2], key = tostring(itemId), itemId = itemId,
                    npc = m.npc, zone = m.name, recorded = true })
            end
        end
    end
    local side = Sources.SIDES[ctx.faction or ""]
    for key, s in pairs(data.recipeSources or {}) do
        local spellId = tonumber(key)
        if spellId and not ctx.known[spellId] and not s.spec and Sources.RepMet(s, ctx.standings) then
            if s.cost and s.teachers then
                for _, t in ipairs(s.teachers) do
                    if Sources.ForSide(t, side) and not t.faction then
                        offer(spellId, { how = "trainer", price = s.cost, level = s.learn, npc = t.npc, zone = t.zone,
                            listed = true })
                    end
                end
            elseif s.cost and s.trainer and not s.unsure then
                offer(spellId, { how = "trainer", price = s.cost, level = s.learn, listed = true })
            end
            for _, v in ipairs(s.vendors or {}) do
                if s.item and v.price and v.price > 0 and Sources.ForSide(v, side) and not v.faction then
                    offer(spellId, { how = "vendor", price = v.price, level = s.learn, key = tostring(s.item),
                        itemId = s.item, npc = v.npc, zone = v.zone, limited = v.limited, listed = true })
                end
            end
        end
    end
    -- Cheapest first; at the same price, one seen in game, then the lower skill.
    for _, list in pairs(all) do
        table.sort(list, function(a, b)
            if a.price ~= b.price then
                return a.price < b.price
            elseif (a.recorded or false) ~= (b.recorded or false) then
                return a.recorded == true
            end
            return a.level < b.level
        end)
    end
    return all
end

--- The cheapest of a recipe's sources (a LearnSources list) that skill `skill` allows; any
--- level when `skill` is nil. Nil when none.
function Candidates.BestSource(list, skill)
    for _, e in ipairs(list or {}) do
        if not skill or e.level <= skill then
            return e
        end
    end
    return nil
end

--- Whether a learn entry's recipe item is bought on the AH (entries saved before `how` were AH
--- ones unless trained).
function Candidates.FromAH(l)
    return l.how == "ah" or (l.how == nil and not l.trainer)
end

--- Recipes this character could learn now (Candidates.LearnSources), for a profession whose
--- known recipes were read (so "not known" is certain), at a skill it has. A list by spell id.
--- `skillOf(skillLine)` (optional) is the skill to test a recipe's level against: by default your
--- rank; leveling (Planner/Leveling.lua) passes your maximum to find what leveling unlocks.
function Candidates.Learnable(ctx, skillOf)
    skillOf = skillOf or function(skillLine) return ctx.professions[skillLine] end
    local list = {}
    for _, sources in pairs(Candidates.LearnSources(ctx)) do
        local skillLine = sources[1].skillLine
        local e = ctx.professions[skillLine] and Candidates.BestSource(sources, skillOf(skillLine))
        if e then
            list[#list + 1] = e
        end
    end
    table.sort(list, function(a, b) return a.spellId < b.spellId end)
    return list
end

--- Learning recipe `recipe` (from Candidates.Learnable) and crafting with it, sold at `sink`,
--- within ctx's window: the craft as Candidates.EvaluateCraft prices it, plus the recipe's cost.
--- `slack` is how much more than its lowest listing the recipe may cost (copper; the craft's
--- margin in a plan, or what still pays back in time on the Investments tab). Fields added:
--- c.learn = { key, itemId, spellId, level, price, maxBuy, perDay (craft net after risk a
--- day), payback (days) }; profit, capital and minutes include buying and learning it. Returns
--- nil when the craft doesn't pay, or (with `mustPay`) when it doesn't pay back within the window.
function Candidates.EvaluateLearn(ctx, recipe, sink, maxCrafts, state, mustPay)
    -- In a plan the craft pays for the recipe too: its reagents' max prices and the recipe's
    -- share one room, so that all of them at their max prices still make the minimum profit.
    local c = Candidates.EvaluateCraft(ctx, recipe.spellId, sink, maxCrafts, state, mustPay and recipe.price or nil)
    if not c then
        return nil
    end
    local net = c.profit - c.risk - (c.opp or 0)
    local perDay = net / ctx.days
    if perDay <= 0 then
        return nil
    end
    c.learn = { key = recipe.key, itemId = recipe.itemId, spellId = recipe.spellId, level = recipe.level,
        price = recipe.price, perDay = perDay, payback = recipe.price > 0 and recipe.price / perDay or 0,
        trainer = recipe.trainer, how = recipe.how, npc = recipe.npc, zone = recipe.zone, listed = recipe.listed,
        limited = recipe.limited, held = recipe.held, skillLine = recipe.skillLine }
    c.profit = c.profit - recipe.price
    c.capital = c.capital + recipe.price
    -- A trainer recipe is one stop and a held one a use (the trip isn't counted); one bought on
    -- the AH or from a vendor a buy and a use.
    local oneStop = recipe.trainer or recipe.how == "held"
    c.minutes = c.minutes + (oneStop and Candidates.LEARN_MINUTES or (Candidates.BUY_MINUTES + Candidates.LEARN_MINUTES))
    local slack = net - recipe.price - ctx.minProfit
    if mustPay and slack < 0 then
        return nil
    end
    if mustPay then
        c.learn.maxBuy = math.max(recipe.price, math.floor(math.min(Candidates.RECIPE_STRETCH * recipe.price,
            recipe.price * c.stretch)))
    else
        c.learn.maxBuy = math.floor(math.min(Candidates.RECIPE_STRETCH * recipe.price,
            recipe.price + math.max(0, slack) / (1 + Candidates.AH_MARGIN)))
    end
    return c
end

--- Every recipe worth learning and crafting with in ctx's window, for a plan: the best-paying
--- sink of each learnable recipe whose craft pays back its cost within the window.
function Candidates.Learning(ctx)
    local list = {}
    for _, recipe in ipairs(Candidates.Learnable(ctx)) do
        ns.Market.Pause()
        local best
        for _, sink in ipairs(SINKS) do
            local c = (sink == "vendor" or ctx.houses[sink]) and Candidates.EvaluateLearn(ctx, recipe, sink, nil, nil, true)
            if c and (not best or c.profit - c.risk > best.profit - best.risk) then
                best = c
            end
        end
        list[#list + 1] = best
    end
    return list
end

--- Every worthwhile held sale and craft for ctx's window, before plans share out what you
--- hold (Plans re-evaluates them as it packs).
function Candidates.FromHoldings(ctx)
    local list = {}
    for key in pairs(ctx.pool) do
        ns.Market.Pause()
        -- A vendor sale only when no auction house nets more per unit (after risk).
        local best = 0
        for _, sink in ipairs({ "own", "neutral" }) do
            local c = ctx.houses[sink] and Candidates.EvaluateHeld(ctx, key, sink)
            if c then
                list[#list + 1] = c
                best = math.max(best, (c.profit - c.risk) / c.qty)
            end
        end
        local c = Candidates.EvaluateHeld(ctx, key, "vendor")
        if c and c.vendorSell > best then
            list[#list + 1] = c
        end
    end
    for spellId in pairs(ctx.known) do
        ns.Market.Pause()
        for _, sink in ipairs(SINKS) do
            local c = (sink == "vendor" or ctx.houses[sink]) and Candidates.EvaluateCraft(ctx, spellId, sink)
            if c then
                list[#list + 1] = c
            end
        end
    end
    table.sort(list, function(a, b)
        if a.kind ~= b.kind then
            return a.kind < b.kind
        elseif a.key ~= b.key then
            return a.key < b.key
        elseif (a.spellId or 0) ~= (b.spellId or 0) then
            return (a.spellId or 0) < (b.spellId or 0)
        end
        return a.sink < b.sink
    end)
    return list
end

return Candidates
