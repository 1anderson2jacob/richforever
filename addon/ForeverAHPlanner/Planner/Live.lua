-- Live checks: compare a plan step's stored assumption with the listings the auction house
-- window has loaded for that item (docs/spec.md, "Re-validation"). The addon cannot start
-- searches on Forever; it reads the results of searches you make in the window.
-- Pure Lua 5.1 (no WoW API): rows come in already read by Compat.

local _, ns = ...
ns = ns or {}

local Live = {}
ns.Live = Live

--- Our item key ("id" or "id:bonus.lists", bonus ids sorted) from an item link. The link's
--- fields after "item:" are id, enchant, 4 gems, suffix, unique id, link level, spec,
--- modifier mask, context, then the number of bonus ids and the ids themselves.
function Live.KeyFromLink(link)
    local body = type(link) == "string" and string.match(link, "item:([%-%d:]+)")
    if not body then
        return nil
    end
    local fields, start = {}, 1
    while true do
        local stop = string.find(body, ":", start, true)
        fields[#fields + 1] = string.sub(body, start, (stop or 0) - 1)
        if not stop then
            break
        end
        start = stop + 1
    end
    local id = tonumber(fields[1])
    if not id then
        return nil
    end
    local n = tonumber(fields[13]) or 0
    local bonus = {}
    for i = 1, n do
        local b = tonumber(fields[13 + i])
        if b then
            bonus[#bonus + 1] = b
        end
    end
    if #bonus == 0 then
        return tostring(id)
    end
    table.sort(bonus)
    return id .. ":" .. table.concat(bonus, ".")
end

--- Other sellers' listings, cheapest first. A row is { unit, qty, own, whole, key }:
--- unit price in copper, own = listed by you, whole = must be bought as one auction (items,
--- not commodities), key = the item key when the row knows it.
local function others(rows)
    local list = {}
    for _, r in ipairs(rows) do
        if not r.own and r.unit and r.unit > 0 and (r.qty or 0) > 0 then
            list[#list + 1] = r
        end
    end
    table.sort(list, function(a, b)
        return a.unit < b.unit
    end)
    return list
end

--- Rows for the step's exact item key. Item results carry links and so keys; when none of
--- them matches a suffixed key (the client may name variants differently from the API), all
--- rows are used and `mixed` is set so the panel can say so.
function Live.ForKey(rows, key)
    local exact, keyed = {}, false
    for _, r in ipairs(rows) do
        if r.key then
            keyed = true
            if r.key == key then
                exact[#exact + 1] = r
            end
        end
    end
    if not keyed then
        return rows, false
    elseif #exact > 0 then
        return exact, false
    end
    return rows, true
end

--- Buy step: how many units are listed at or below the step's max price, and what the
--- cheapest `step.qty` of them cost. The window fills a commodity order cheapest first, so
--- `cost` is what its buy dialog should show.
--- Returns { lowest, available, buyQty, cost, avg, ok, short }.
function Live.CheckBuy(step, rows)
    local list = others(rows)
    local r = { lowest = list[1] and list[1].unit, available = 0, buyQty = 0, cost = 0 }
    for _, row in ipairs(list) do
        if row.unit > step.price then
            break
        end
        r.available = r.available + row.qty
        local room = step.qty - r.buyQty
        local take = math.min(row.qty, room)
        if row.whole and row.qty > room then
            take = 0
        end
        r.buyQty = r.buyQty + take
        r.cost = r.cost + take * row.unit
    end
    r.ok = r.buyQty >= 1
    r.short = r.buyQty < step.qty
    r.avg = r.buyQty > 0 and r.cost / r.buyQty or nil
    return r
end

--- Post step: the price to post at now. Undercut the lowest other listing by one step,
--- between 0.9 x market value and market value (the planner's rule, Market.SellPrice). The
--- check fails when undercutting would sell below the step's break-even (`minPrice`); the
--- price then rises to break-even, and you would not be the lowest listing.
--- Returns { lowest, price, ok, notLowest, floor }.
function Live.CheckPost(step, rows)
    local Market = ns.Market
    local list = others(rows)
    local lowest = list[1] and list[1].unit
    local value = step.value or step.price
    local floorPrice = math.floor(Market.FLOOR_MV * value)
    local price = value
    if lowest then
        price = math.min(lowest - Market.UNDERCUT, value)
    end
    price = math.max(price, floorPrice)
    local minPrice = step.minPrice or 0
    local ok = lowest == nil or lowest - Market.UNDERCUT >= minPrice
    price = math.max(price, minPrice)
    return {
        lowest = lowest,
        price = price,
        ok = ok,
        notLowest = lowest ~= nil and price >= lowest,
        floor = math.max(floorPrice, minPrice),
    }
end

return Live
