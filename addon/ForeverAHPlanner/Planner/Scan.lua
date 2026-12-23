-- AH scans: turn the auctions a full scan read (UI/Scanner.lua) into the same per-item figures
-- the collector publishes (min, qty, p10, p25, market value), store them compactly, and lay
-- them over the data file's house so the planner prices with them. Sale rates, trend and
-- volatility still come from the data file: one scan can't see sales.
-- Pure Lua 5.1 (no WoW API) so tests/run.lua can run it. docs/spec.md, "AH scan".

local _, ns = ...
ns = ns or {}

local Scan = {}
ns.Scan = Scan

-- The AH answers one full (replicate) scan per 15 minutes; Auctionator keeps the same limit.
Scan.MIN_INTERVAL = 15 * 60

--- Quantity-weighted quantile over points sorted by unit price (packages/collector
--- src/ingest/aggregate.ts, weightedQuantile).
local function weightedQuantile(sorted, q)
    if #sorted == 0 then
        return nil
    end
    local total = 0
    for _, p in ipairs(sorted) do
        total = total + p.qty
    end
    local target, cum = q * total, 0
    for _, p in ipairs(sorted) do
        cum = cum + p.qty
        if cum >= target then
            return p.unit
        end
    end
    return sorted[#sorted].unit
end
Scan.WeightedQuantile = weightedQuantile

--- Market value: the cheapest 15% of supply, extended toward 30% while the next price is
--- within 20% of the previous, then the weighted median (aggregate.ts, marketValue).
local function marketValue(sorted)
    if #sorted == 0 then
        return nil
    end
    local total = 0
    for _, p in ipairs(sorted) do
        total = total + p.qty
    end
    local taken, cum = {}, 0
    for _, p in ipairs(sorted) do
        if #taken > 0 then
            if cum >= 0.3 * total then
                break
            end
            if cum >= 0.15 * total and p.unit > taken[#taken].unit * 1.2 then
                break
            end
        end
        taken[#taken + 1] = p
        cum = cum + p.qty
    end
    return weightedQuantile(taken, 0.5)
end
Scan.MarketValue = marketValue

--- Copper per unit for an auction's buyout, rounded as the collector rounds it; 0 when the
--- auction is bid-only.
function Scan.UnitPrice(buyout, qty)
    if not buyout or buyout <= 0 or not qty or qty <= 0 then
        return 0
    end
    return math.floor(buyout / qty + 0.5)
end

--- Per-item figures from scanned auctions { key, unit, qty } (unit 0 = bid-only). Returns
--- { [key] = { min, qty, p10, p25, mv } } with 0 for "none" (an item with only bids has
--- min 0, qty 0, mv 0), and the number of items.
function Scan.Aggregate(auctions)
    local groups = {}
    for _, a in ipairs(auctions) do
        local g = groups[a.key]
        if not g then
            g = {}
            groups[a.key] = g
        end
        if a.unit > 0 and a.qty > 0 then
            g[#g + 1] = { unit = a.unit, qty = a.qty }
        end
    end
    local items, count = {}, 0
    for key, g in pairs(groups) do
        table.sort(g, function(x, y)
            return x.unit < y.unit
        end)
        local qty = 0
        for _, p in ipairs(g) do
            qty = qty + p.qty
        end
        items[key] = {
            min = g[1] and g[1].unit or 0,
            qty = qty,
            p10 = weightedQuantile(g, 0.1) or 0,
            p25 = weightedQuantile(g, 0.25) or 0,
            mv = marketValue(g) or 0,
        }
        count = count + 1
    end
    return items, count
end

--- Item key ("id", "id:bonus.lists", "id:p<species>") of a scanned auction, from its link.
--- Battle pets come as battlepet: links, keyed by species like the collector does.
function Scan.KeyFromLink(link, itemId)
    if type(link) ~= "string" then
        return nil
    end
    local species = string.match(link, "battlepet:(%d+)")
    if species then
        return itemId and (itemId .. ":p" .. species) or nil
    end
    return ns.Live.KeyFromLink(link)
end

local FIELDS = { "min", "qty", "p10", "p25", "mv" }

--- One string, one line per item ("key=min,qty,p10,p25,mv"): saved variables hold it as a
--- single constant, so a scan of any size can't hit Lua 5.1's per-function constant limit
--- when the client loads them (docs/spec.md, Data file).
function Scan.Encode(items)
    local keys = {}
    for key in pairs(items) do
        keys[#keys + 1] = key
    end
    table.sort(keys)
    local lines = {}
    for i, key in ipairs(keys) do
        local s = items[key]
        -- %.0f, not %d: the client's %d stops at 2^31 - 1 (214,748g in copper) and errors above it;
        -- buyouts go up to 9,999,999g 99s 99c.
        lines[i] = string.format("%s=%.0f,%.0f,%.0f,%.0f,%.0f", key, s.min, s.qty, s.p10, s.p25, s.mv)
    end
    lines[#lines + 1] = ""
    return table.concat(lines, "\n")
end

function Scan.Decode(text)
    local items = {}
    for key, a, b, c, d, e in string.gmatch(text or "", "([^=\n]+)=(%d+),(%d+),(%d+),(%d+),(%d+)\n") do
        items[key] = { min = tonumber(a), qty = tonumber(b), p10 = tonumber(c), p25 = tonumber(d), mv = tonumber(e) }
    end
    return items
end

--- The data file's `house` with its listings replaced by the scan's `items`, taken at `at`.
--- Every item keeps its sale figures (sold per day, sell-through, trend, volatility,
--- confidence, mvMed); its min, qty, p10 and p25 come from the scan, 0 when the scan didn't
--- see it listed (sold out since). Market value comes from the scan when it saw a buyout,
--- else the file's stays. Items only the scan saw are added with no sale history (mvMed =
--- their market value). Everything else (id, cut, hourly, ...) reads through to `house`.
function Scan.Overlay(itemFields, house, items, at)
    local idx = {}
    for i, name in ipairs(itemFields) do
        idx[name] = i
    end
    local width = #itemFields
    local function put(row, name, value)
        if idx[name] then
            row[idx[name]] = value
        end
    end
    local out = {}
    for key, row in pairs(house.items) do
        local copy = {}
        for i = 1, width do
            copy[i] = row[i]
        end
        local s = items[key]
        for _, name in ipairs(FIELDS) do
            if name ~= "mv" then
                put(copy, name, s and s[name] or 0)
            end
        end
        if s and s.mv > 0 then
            put(copy, "mv", s.mv)
        end
        out[key] = copy
    end
    for key, s in pairs(items) do
        if not out[key] and s.mv > 0 then
            local row = {}
            for i = 1, width do
                row[i] = 0
            end
            for _, name in ipairs(FIELDS) do
                put(row, name, s[name])
            end
            put(row, "mvMed", s.mv)
            out[key] = row
        end
    end
    return setmetatable({ items = out, scannedAt = at }, { __index = house })
end

return Scan
