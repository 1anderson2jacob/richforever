-- Leveling a profession (2d part 2): the cheapest way from one skill to another with the
-- recipes you know, plus any a trainer or the AH can teach on the way. Pure Lua 5.1 (no WoW API).
--
-- Skill-up chance (docs/spec.md, "Leveling"): orange (below the recipe's yellow level) always
-- gives a point, gray (at or above its gray level) never does, and in between the chance falls
-- in a straight line, (gray - skill) / (gray - yellow): 100% at yellow, 50% where it turns green,
-- 0% at gray. This is the community's formula, not an official one; the addon logs real
-- skill-ups (Core/Detect.lua) so it can be checked.

local _, ns = ...
ns = ns or {}

local Leveling = {}
ns.Leveling = Leveling

-- What a leveling craft's output is counted as worth: its vendor price, or this share of its
-- AH value after the cut if that is more. Leveling makes far more of an item than the market
-- takes at full price, so only half its value is counted.
Leveling.RESALE_SHARE = 0.5
Leveling.MAX_POINTS = 300 -- the most points one path covers

--- Chance that a cast of recipe `r` (Holdings.Recipe) at `skill` gives a point, 0..1. Recipes
--- without skill thresholds in the data (yellow and gray 0) give none.
function Leveling.Chance(r, skill)
    local yellow, gray = r.yellow or 0, r.gray or 0
    if gray <= 0 or skill >= gray then
        return 0
    elseif skill < yellow then
        return 1
    elseif gray <= yellow then
        return 0
    end
    return (gray - skill) / (gray - yellow)
end

--- What one cast of `r` costs net, in copper: reagents (from a vendor when one sells them, else at
--- the AH's value) minus what it makes is worth (Leveling.RESALE_SHARE). Also returns the
--- reagents' cost alone and their unit prices { [key] = { price, vendor } }. nil when a reagent
--- has no price (not on the AH, not sold by a vendor).
function Leveling.CastCost(ctx, r)
    local reagents, units = 0, {}
    for key, per in pairs(r.reagents or {}) do
        local price, vendor = Leveling.ReagentPrice(ctx, key)
        if not price then
            return nil
        end
        units[key] = { price = price, vendor = vendor }
        reagents = reagents + per * price
    end
    return reagents - Leveling.Resale(ctx, r), reagents, units
end

--- A reagent's unit price for leveling: a vendor's when one sells it (and true), else its AH
--- value on your faction's house (and false); nil when it has neither.
function Leveling.ReagentPrice(ctx, key)
    local s = ctx.data.static[key]
    local vendor = s and s.vendorBuy or 0
    if vendor > 0 then
        return vendor, true
    end
    local it = ns.Market.View(ctx.fields, ctx.houses.own, key)
    if it and it.value > 0 then
        return it.value, false
    end
    return nil
end

--- What one cast of `r` makes is counted as worth (Leveling.RESALE_SHARE), in copper.
function Leveling.Resale(ctx, r)
    if (r.item or 0) <= 0 then
        return 0
    end
    local own = ctx.houses.own
    local it = ns.Market.View(ctx.fields, own, tostring(r.item))
    local ah = it and math.floor(Leveling.RESALE_SHARE * it.value * (1 - (own.cut or 0))) or 0
    return math.max(ns.Candidates.VendorSell(ctx, r.item), ah) * (r.qty or 1)
end

--- Units of reagent `key` a leveling path can count on: what you hold (ctx.pool) plus what your
--- AH lists at or below a leveling buy's max price (Plans.LEVEL_BUY_STRETCH over its value).
--- Market.Depth models the cheapest quarter of the listings; when even that end is within the max
--- price, every listed unit counts. An AH scan replaces the data file's listings (Planner/Scan.lua),
--- so an item the scan found none of has none. (18 Dec 2026, the user: Leatherworking planned 57
--- Fine Leather Gloves for Dark Leather Gloves with 2 listed, and still did after a scan found 0.)
function Leveling.Supply(ctx, key)
    local Market = ns.Market
    local held = ctx.pool and ctx.pool[key] and ctx.pool[key].all or 0
    local it = Market.View(ctx.fields, ctx.houses.own, key)
    local listed = 0
    if it and it.value > 0 and it.qty > 0 then
        local max = math.ceil(ns.Plans.LEVEL_BUY_STRETCH * it.value)
        local depth = Market.Depth(it)
        if #depth > 0 and depth[#depth][2] <= max then
            listed = it.qty
        else
            listed = math.floor(Market.UnitsAtOrBelow(depth, max))
        end
    end
    return held + listed
end

local madeByOf = setmetatable({}, { __mode = "k" }) -- data file -> { [itemId] = { spellId, ... } }

--- The recipes in data file `data` that make `itemId`, lowest spell id first.
local function madeBy(data, itemId)
    local index = madeByOf[data]
    if not index then
        index = {}
        local at
        for i, name in ipairs(data.recipeFields or {}) do
            if name == "item" then
                at = i
            end
        end
        for key, row in pairs(at and data.recipes or {}) do
            local item, spellId = row[at], tonumber(key)
            if spellId and item and item > 0 then
                index[item] = index[item] or {}
                table.insert(index[item], spellId)
            end
        end
        for _, list in pairs(index) do
            table.sort(list)
        end
        madeByOf[data] = index
    end
    return index[itemId] or {}
end

Leveling.TOOL_DEPTH = 2 -- a tool's recipe may need a tool (an Arclight Spanner needs a hammer); no deeper

--- The cheapest way to get a tool you don't hold while leveling profession `skillLine` (`items`:
--- what serves as it, a recipe's `tools` entry, Candidates.MissingTools): buy one on your AH (its
--- cheapest listing) or from a vendor, or craft one with a recipe you know or a recipe of
--- `skillLine` you can learn (Candidates.LearnSources), its reagents bought and its own tools got
--- the same way. { key, itemId, how ("ah", "vendor" or "craft"), price (copper: all it costs,
--- with a recipe to learn and the craft's tools), level (the skill it can be had at: its recipe's
--- or its tools' learn level, else 0), and for a craft spellId, learn (a LearnSources entry, nil
--- when known), reagents ({ [key] = { units, price, vendor } }), reagentCost and tools (its own,
--- to get first) }, or nil when there's no way. Once per context, profession and tool.
function Leveling.ToolSource(ctx, items, skillLine, depth)
    local C = ns.Candidates
    ctx.toolSources = ctx.toolSources or {}
    local cacheKey = skillLine .. ":" .. items[1]
    if ctx.toolSources[cacheKey] ~= nil then
        return ctx.toolSources[cacheKey] or nil
    end
    ctx.toolSources[cacheKey] = false -- a tool whose making needs itself has no way
    depth = depth or 1
    local best
    local function consider(t)
        if not best or t.price < best.price or (t.price == best.price and t.level < best.level) then
            best = t
        end
    end
    for _, id in ipairs(items) do
        local key = tostring(id)
        local s = ctx.data.static and ctx.data.static[key]
        if s and (s.vendorBuy or 0) > 0 then
            consider({ how = "vendor", price = s.vendorBuy, level = 0, itemId = id, key = key })
        end
        local it = not ctx.skip[key .. "@own"] and ns.Market.View(ctx.fields, ctx.houses.own, key)
        if it and it.qty > 0 and it.min > 0 then
            consider({ how = "ah", price = it.min, level = 0, itemId = id, key = key })
        end
        for _, spellId in ipairs(madeBy(ctx.data, id)) do
            local r = ns.Holdings.Recipe(ctx.data, spellId)
            local learn = not ctx.known[spellId] and r.skillLine == skillLine
                and C.BestSource(C.LearnSources(ctx)[spellId]) or nil
            local reagentCost, units
            if (ctx.known[spellId] or learn) and C.Craftable(ctx, r, true) then
                reagentCost, units = select(2, Leveling.CastCost(ctx, r))
            end
            local price, level, tools = reagentCost, learn and learn.level or 0, {}
            if price then
                price = price + (learn and learn.price or 0)
                for _, need in ipairs(C.MissingTools(ctx, r) or {}) do
                    local t = depth < Leveling.TOOL_DEPTH and Leveling.ToolSource(ctx, need, skillLine, depth + 1)
                    if not t then
                        price = nil
                        break
                    end
                    tools[#tools + 1] = t
                    price, level = price + t.price, math.max(level, t.level)
                end
            end
            if price then
                local reagents = {}
                for k, u in pairs(units) do
                    reagents[k] = { units = r.reagents[k], price = u.price, vendor = u.vendor }
                end
                consider({ how = "craft", price = price, level = level, itemId = id, key = key, spellId = spellId,
                    learn = learn, reagents = reagents, reagentCost = reagentCost, tools = tools })
            end
        end
    end
    ctx.toolSources[cacheKey] = best or false
    return best
end

--- The cheapest way to craft reagent `key` while leveling `skillLine`: a recipe you know (any
--- profession: smelting bars for Blacksmithing) or one of `skillLine` you can learn
--- (Candidates.LearnSources), with no cooldown and no tool you lack, its own reagents bought (one
--- level deep). { key, itemId, spellId, r, makes (units a cast makes), perUnit (copper: its
--- reagents per unit made), units ({ [key] = { price, vendor } }, its reagents' prices), learn
--- (a LearnSources entry, nil when known) }, or nil. Once per context, profession and reagent.
local function reagentCraft(ctx, key, skillLine)
    ctx.reagentCrafts = ctx.reagentCrafts or {}
    local cacheKey = skillLine .. ":" .. key
    if ctx.reagentCrafts[cacheKey] ~= nil then
        return ctx.reagentCrafts[cacheKey] or nil
    end
    local C = ns.Candidates
    local best
    for _, spellId in ipairs(madeBy(ctx.data, tonumber(key))) do
        local r = ns.Holdings.Recipe(ctx.data, spellId)
        local learn = r and not ctx.known[spellId] and r.skillLine == skillLine
            and C.BestSource(C.LearnSources(ctx)[spellId]) or nil
        if r and (ctx.known[spellId] or learn) and (r.cooldown or 0) <= 0 and not (r.reagents or {})[key]
            and C.Craftable(ctx, r, true) and #(C.MissingTools(ctx, r) or {}) == 0 then
            local _, reagentCost, units = Leveling.CastCost(ctx, r)
            if reagentCost then
                local makes = (r.qty or 0) > 0 and r.qty or 1
                local perUnit = reagentCost / makes
                if not best or perUnit < best.perUnit or (perUnit == best.perUnit and best.learn and not learn) then
                    best = { key = key, itemId = tonumber(key), spellId = spellId, r = r, makes = makes,
                        perUnit = perUnit, units = units, learn = learn }
                end
            end
        end
    end
    ctx.reagentCrafts[cacheKey] = best or false
    return best
end

--- The ways to cast recipe `r` while leveling `skillLine`: its reagents bought (vendor or AH), and,
--- when you can craft some of the AH ones (reagentCraft), those crafted and the rest bought. Each
--- { cost (net per cast), units ({ [key] = { price, vendor } }: what is bought), uses ({ [key] =
--- AH units per cast}, a crafted reagent's own reagents included), subs (the reagentCraft entries,
--- by key order; nil when none) }. Bought first, the AH's listings are the limit (Leveling.Supply);
--- crafting carries on past them.
local function castWays(ctx, r, skillLine)
    local ways = {}
    local resale = Leveling.Resale(ctx, r)
    local function way(craft)
        local total, units, uses, subs = 0, {}, {}, {}
        local keys = {}
        for key in pairs(r.reagents or {}) do
            keys[#keys + 1] = key
        end
        table.sort(keys)
        for _, key in ipairs(keys) do
            local per = r.reagents[key]
            local price, vendor = Leveling.ReagentPrice(ctx, key)
            local sub = craft and not vendor and reagentCraft(ctx, key, skillLine)
            if sub then
                subs[#subs + 1] = sub
                total = total + per * sub.perUnit
                for k, u in pairs(sub.units) do
                    if not u.vendor then
                        uses[k] = (uses[k] or 0) + per * sub.r.reagents[k] / sub.makes
                    end
                end
            elseif price then
                units[key] = { price = price, vendor = vendor }
                total = total + per * price
                if not vendor then
                    uses[key] = (uses[key] or 0) + per
                end
            else
                return nil
            end
        end
        if craft and #subs == 0 then
            return nil
        end
        return { cost = total - resale, units = units, uses = uses, subs = craft and subs or nil }
    end
    ways[#ways + 1] = way(false)
    ways[#ways + 1] = way(true)
    return ways
end

--- The recipes of profession `skillLine` a path may use: known ones, and ones you could learn
--- (Candidates.LearnSources, at any level), one entry per way to cast it (castWays), each with
--- { spellId, r, cost (net per cast), units, uses, subs (castWays), learn = nil or a LearnSources
--- entry, tools = nil or the tools to get first (Leveling.ToolSource) }. A recipe needing a tool
--- you don't hold and can't get isn't one.
local function options(ctx, skillLine)
    local H = ns.Holdings
    local list, seen = {}, {}
    local function add(spellId, learn)
        local r = H.Recipe(ctx.data, spellId)
        -- A recipe with a cooldown (the transmutes) can't be cast over and over; one needing a
        -- workstation you said not to use (settings tab) isn't counted.
        if not r or r.skillLine ~= skillLine or (r.gray or 0) <= 0 or (r.cooldown or 0) > 0
            or not ns.Candidates.Craftable(ctx, r, true) then
            return
        end
        local entries = seen[spellId]
        if entries then
            for _, e in ipairs(entries) do
                if learn and e.learn and learn.price < e.learn.price then
                    e.learn = learn
                end
            end
            return
        end
        local ways = castWays(ctx, r, skillLine)
        if #ways == 0 then
            return
        end
        local tools
        for _, items in ipairs(ns.Candidates.MissingTools(ctx, r) or {}) do
            local t = Leveling.ToolSource(ctx, items, skillLine)
            if not t then
                return
            end
            tools = tools or {}
            tools[#tools + 1] = t
        end
        entries = {}
        for _, w in ipairs(ways) do
            local e = { spellId = spellId, r = r, cost = w.cost, units = w.units, uses = w.uses, subs = w.subs,
                learn = learn, tools = tools }
            entries[#entries + 1] = e
            list[#list + 1] = e
        end
        seen[spellId] = entries
    end
    for spellId in pairs(ctx.known) do
        add(spellId, nil)
    end
    -- What you could learn (held, the AH, trainers, vendors: Candidates.LearnSources), at any level.
    for spellId, sources in pairs(ns.Candidates.LearnSources(ctx)) do
        if sources[1].skillLine == skillLine then
            add(spellId, sources[1])
        end
    end
    -- By spell id, bought before crafted (a stable order: ties go to the first).
    table.sort(list, function(a, b)
        if a.spellId ~= b.spellId then
            return a.spellId < b.spellId
        end
        return not a.subs and b.subs ~= nil
    end)
    return list
end

--- What each option waits for, as unlocks paid for once: learning it and the recipes crafting its
--- reagents (keyed by spell id) and each tool it needs ("tool:" .. the tool's key, shared by every
--- recipe needing it). Sets e.needs
--- (unlock keys) and e.level (the skill it's first usable at); returns the unlocks { key, price },
--- in option order.
local function unlocksOf(opts)
    local list, byKey = {}, {}
    local function unlock(key, price)
        if not byKey[key] then
            byKey[key] = { key = key, price = price }
            list[#list + 1] = byKey[key]
        end
    end
    for _, e in ipairs(opts) do
        e.needs, e.level = {}, 0
        if e.learn then
            e.needs[1], e.level = e.spellId, e.learn.level
            unlock(e.spellId, e.learn.price)
        end
        for _, t in ipairs(e.tools or {}) do
            local key = "tool:" .. t.key
            e.needs[#e.needs + 1] = key
            e.level = math.max(e.level, t.level)
            unlock(key, t.price)
        end
        for _, sub in ipairs(e.subs or {}) do
            if sub.learn then
                e.needs[#e.needs + 1] = sub.spellId
                e.level = math.max(e.level, sub.learn.level)
                unlock(sub.spellId, sub.learn.price)
            end
        end
    end
    return list
end

--- Whether `casts` more casts of option `e` fit what the AH and your bags can supply, `used`
--- being what earlier points took. One cast is kept spare: segments round their casts up.
local function fits(e, casts, used, supply)
    for key, per in pairs(e.uses) do
        if (used[key] or 0) + per * (casts + 1) > supply[key] then
            return false
        end
    end
    return true
end

--- The cheapest recipe for each point from `from` to `to` among `opts` (each only from its level,
--- only while every unlock it needs is `allowed`, and only while the AH reagents it buys last:
--- `supply`, { [key] = units }, taken point by point from the lowest skill), as { [skill] = { e,
--- casts } }, and the total.
local function greedy(opts, from, to, allowed, supply)
    local per, total, used = {}, 0, {}
    for skill = from, to - 1 do
        ns.Market.Pause()
        local best, bestCost
        for _, e in ipairs(opts) do
            local usable = e.level <= skill
            for _, k in ipairs(e.needs) do
                usable = usable and allowed[k] == true
            end
            local p = usable and Leveling.Chance(e.r, skill) or 0
            if p > 0 then
                -- A cast that makes money still costs time: never count a point as free.
                local cost = math.max(e.cost, 1) / p
                if (not best or cost < bestCost) and fits(e, 1 / p, used, supply) then
                    best, bestCost = e, cost
                end
            end
        end
        if not best then
            return nil, skill -- no recipe gives a point here
        end
        local casts = 1 / Leveling.Chance(best.r, skill)
        for key, units in pairs(best.uses) do
            used[key] = (used[key] or 0) + units * casts
        end
        per[skill] = { e = best, casts = casts }
        total = total + best.cost * casts
    end
    return per, total
end

--- The highest skill profession `skillLine` can be leveled to: its maximum (ctx.professionMax),
--- raised by each next rank you can gain (Planner/Ranks.lua), and why it stops there (nil at
--- the top, or when the maximum isn't known: then nil and no limit is applied).
function Leveling.Reach(ctx, skillLine)
    local max = ctx.professionMax and ctx.professionMax[skillLine]
    if not max then
        return nil
    end
    local reach, _, why = ns.Ranks.Reach(ctx, skillLine, max)
    return reach, why
end

--- The cheapest path from skill `from` to `to` in profession `skillLine`. ctx is a
--- Candidates.Context (known, trainers, houses, data, professionMax). Recipes to learn are kept
--- only when the points they cover save more than they cost. Past the profession's maximum the
--- path gains the next ranks (Planner/Ranks.lua) when it reaches each old maximum. Returns
--- { from, to, cost (copper: expected crafting cost net of resale, plus recipes and ranks),
--- casts, segments = { { spellId, from, to, casts, cost } }, learn = { { spellId, price, level,
--- trainer, key, itemId, at (skill first used) } }, ranks = { Ranks.Next entries, at = the old
--- maximum }, tools = { { key, itemId, how, price, spellId, reagents, at (skill first needed),
--- forSpell (the recipe needing it) } } (tools you don't hold, Leveling.ToolSource; a bought one
--- is in reagents, a crafted one's reagents too), crafts = { { key, itemId, spellId, casts, makes,
--- units (needed), reagents (per cast: { [key] = { units, price, vendor } }), at, forSpell } }
--- (reagents crafted because buying them costs more or the AH runs out: Leveling.Supply; their
--- own reagents are in reagents), reagents = { [key] = { units, price, vendor } }
--- (a rank quest's items included; `held` of them are yours already, `pool` what you hold in all),
--- spend (gold paid out: reagents, recipes and ranks, before any resale), minutes }, or nil and
--- the skill no recipe can pass, or nil, the highest maximum reachable and why (a rank you
--- can't gain).
function Leveling.Path(ctx, skillLine, from, to)
    to = math.min(to, from + Leveling.MAX_POINTS)
    if to <= from then
        return { skillLine = skillLine, from = from, to = from, cost = 0, casts = 0, segments = {}, learn = {},
            ranks = {}, reagents = {}, spend = 0, minutes = 0, tools = {}, crafts = {} }
    end
    local ranks = {}
    local max = ctx.professionMax and ctx.professionMax[skillLine]
    if max and to > max then
        local reach, list, why = ns.Ranks.Reach(ctx, skillLine, max)
        if to > reach then
            return nil, reach, why
        end
        for _, r in ipairs(list) do
            if r.at < to then
                ranks[#ranks + 1] = r
            end
        end
    end
    local opts = options(ctx, skillLine)
    local unlocks = unlocksOf(opts)
    local allowed = {}
    for _, u in ipairs(unlocks) do
        allowed[u.key] = true
    end
    local supply = setmetatable({}, { __index = function(t, key)
        local units = Leveling.Supply(ctx, key)
        t[key] = units
        return units
    end })
    local per, total = greedy(opts, from, to, allowed, supply)
    if not per then
        return nil, total
    end
    -- Recipes to learn and tools to get that no point uses are dropped at once; then the used
    -- ones that don't save more than they cost, the least useful first (each check re-plans
    -- without it).
    local used = {}
    for skill = from, to - 1 do
        for _, k in ipairs(per[skill].e.needs) do
            used[k] = true
        end
    end
    for _, u in ipairs(unlocks) do
        if not used[u.key] then
            allowed[u.key] = nil
        end
    end
    local changed = true
    while changed do
        changed = false
        local worst, worstGain
        for _, u in ipairs(unlocks) do
            if allowed[u.key] then
                allowed[u.key] = nil
                local ok, without = greedy(opts, from, to, allowed, supply)
                allowed[u.key] = true
                -- Without it the path may be impossible (greedy returns nil and the stuck skill).
                local gain = ok and (without - total - u.price) or math.huge
                if gain <= 0 and (not worst or gain < worstGain) then
                    worst, worstGain = u, gain
                end
            end
        end
        if worst then
            allowed[worst.key] = nil
            per, total = greedy(opts, from, to, allowed, supply)
            changed = true
        end
    end

    local path = { skillLine = skillLine, from = from, to = to, cost = 0, casts = 0, segments = {}, learn = {},
        ranks = ranks, reagents = {}, spend = 0, tools = {}, crafts = {} }
    local seg
    for skill = from, to - 1 do
        local p = per[skill]
        if not seg or seg.e ~= p.e then
            seg = { e = p.e, spellId = p.e.spellId, from = skill, to = skill + 1, expected = 0 }
            path.segments[#path.segments + 1] = seg
        end
        seg.to = skill + 1
        seg.expected = seg.expected + p.casts
    end
    local learned = {}
    local function buy(key, units, price, vendor)
        local acc = path.reagents[key] or { units = 0, price = price, vendor = vendor }
        acc.units = acc.units + units
        path.reagents[key] = acc
    end
    local function learnAt(spellId, l, at)
        if learned[spellId] then
            return
        end
        learned[spellId] = true
        path.learn[#path.learn + 1] = { spellId = spellId, price = l.price, level = l.level, trainer = l.trainer,
            how = l.how, npc = l.npc, zone = l.zone, listed = l.listed, limited = l.limited, held = l.held,
            key = l.key, itemId = l.itemId, skillLine = skillLine, at = at }
        path.cost = path.cost + l.price
        path.spend = path.spend + l.price
    end
    -- A tool, got before the first stretch that needs it (a craft's own tools before it): bought
    -- with the reagents, or crafted (its recipe learned first, its reagents bought with the rest).
    local got, craftOf = {}, {}
    local function getTool(t, at, forSpell)
        if got[t] then
            return
        end
        got[t] = true
        for _, sub in ipairs(t.tools or {}) do
            getTool(sub, at, t.spellId)
        end
        path.tools[#path.tools + 1] = { key = t.key, itemId = t.itemId, how = t.how, price = t.price,
            spellId = t.spellId, reagents = t.reagents, at = at, forSpell = forSpell }
        if t.how == "craft" then
            if t.learn then
                learnAt(t.spellId, t.learn, at)
            end
            for key, u in pairs(t.reagents) do
                buy(key, u.units, u.price, u.vendor)
            end
            path.cost = path.cost + t.reagentCost
            path.casts = path.casts + 1
        else
            buy(t.key, 1, t.price, t.how == "vendor")
            path.cost = path.cost + t.price
        end
    end
    for _, s in ipairs(path.segments) do
        s.casts = math.ceil(s.expected - 1e-9)
        s.itemId = (s.e.r.item or 0) > 0 and s.e.r.item or nil
        s.cost = math.floor(s.casts * s.e.cost)
        path.casts = path.casts + s.casts
        path.cost = path.cost + s.cost
        for key, u in pairs(s.e.units) do
            buy(key, s.e.r.reagents[key] * s.casts, u.price, u.vendor)
        end
        for _, t in ipairs(s.e.tools or {}) do
            getTool(t, s.from, s.spellId)
        end
        if s.e.learn then
            learnAt(s.spellId, s.e.learn, s.from)
        end
        -- Reagents crafted rather than bought: one craft per reagent and recipe, made before the
        -- first stretch using it (its recipe learned first), its own reagents bought with the rest.
        for _, sub in ipairs(s.e.subs or {}) do
            local c = craftOf[sub]
            if not c then
                c = { key = sub.key, itemId = sub.itemId, spellId = sub.spellId, how = "craft", makes = sub.makes,
                    units = 0, at = s.from, forSpell = s.spellId, sub = sub }
                craftOf[sub] = c
                path.crafts[#path.crafts + 1] = c
                if sub.learn then
                    learnAt(sub.spellId, sub.learn, s.from)
                end
            end
            c.units = c.units + s.e.r.reagents[sub.key] * s.casts
        end
        s.e = nil
    end
    for _, c in ipairs(path.crafts) do
        local sub = c.sub
        c.sub, c.casts = nil, math.ceil(c.units / c.makes - 1e-9)
        c.reagents = {}
        for key, u in pairs(sub.units) do
            c.reagents[key] = { units = sub.r.reagents[key], price = u.price, vendor = u.vendor }
            buy(key, sub.r.reagents[key] * c.casts, u.price, u.vendor)
        end
        path.casts = path.casts + c.casts
    end
    -- Ranks: their cost; a quest's items are bought with the reagents.
    local rankMinutes = 0
    for _, r in ipairs(ranks) do
        path.cost = path.cost + r.price
        rankMinutes = rankMinutes + (r.minutes or 0)
        if r.items then
            for key, it in pairs(r.items) do
                local acc = path.reagents[key] or { units = 0, price = it.price, vendor = it.vendor }
                acc.units = acc.units + it.units
                path.reagents[key] = acc
            end
        else
            path.spend = path.spend + r.price
        end
    end
    -- What you hold (ctx.pool: the places the settings tab lets plans use, less what the followed
    -- plan sells) is used before anything is bought (17 Dec 2026, the user: 19 Soul Dust in bags,
    -- and the plan still bought 11). `held` units aren't bought; `spend` is gold paid out.
    for key, u in pairs(path.reagents) do
        u.pool = ctx.pool[key] and ctx.pool[key].all or 0
        u.held = math.min(math.ceil(u.units), u.pool)
        path.spend = path.spend + math.max(0, u.units - u.held) * u.price
    end
    local C = ns.Candidates
    local crafted = 0
    for _, t in ipairs(path.tools) do
        crafted = crafted + (t.how == "craft" and 1 or 0)
    end
    crafted = crafted + #path.crafts
    -- Casting (each recipe's own cast time), then what's around it: opening the window per recipe,
    -- a buy per item you don't hold enough of, learning. Trips are added as the plan's steps are
    -- placed (Travel.PlaceSteps).
    path.castMinutes = 0
    for _, list in ipairs({ path.segments, path.crafts }) do
        for _, x in ipairs(list) do
            path.castMinutes = path.castMinutes + x.casts * C.CastMinutes(ctx, x.spellId)
        end
    end
    for _, t in ipairs(path.tools) do
        path.castMinutes = path.castMinutes + (t.how == "craft" and C.CastMinutes(ctx, t.spellId) or 0)
    end
    path.minutes = path.castMinutes + (#path.segments + crafted) * C.CRAFT_SETUP_MINUTES + rankMinutes
    for _, u in pairs(path.reagents) do
        path.minutes = path.minutes + (math.ceil(u.units) > u.held and C.BUY_MINUTES or 0)
    end
    for _, l in ipairs(path.learn) do
        path.minutes = path.minutes + C.LEARN_MINUTES + ((C.FromAH(l) or l.how == "vendor") and C.BUY_MINUTES or 0)
    end
    return path
end

--- What leveling unlocks (2d part 2): for each profession whose recipes were read, the recipe
--- above your skill (from a trainer you've seen or the AH, up to the highest skill the next
--- ranks open: Leveling.Reach) whose craft repays leveling to it, the ranks on the way and
--- its price soonest. Each is a craft
--- candidate (Candidates.EvaluateLearn at its best sink, over ctx's window) with `leveling` =
--- the path (Leveling.Path), and c.learn.payback, c.learn.total (net cost: leveling, at least 0,
--- plus the recipe) and c.learn.spend (gold paid out first) set for the whole bundle.
function Leveling.Unlocks(ctx)
    local C = ns.Candidates
    local out = {}
    local byLine = {}
    local reach = {}
    local function reachOf(sl)
        if reach[sl] == nil then
            reach[sl] = Leveling.Reach(ctx, sl) or false
        end
        return reach[sl] or nil
    end
    for _, recipe in ipairs(C.Learnable(ctx, reachOf)) do
        local rank = ctx.professions[recipe.skillLine]
        if rank and recipe.level > rank then
            byLine[recipe.skillLine] = byLine[recipe.skillLine] or {}
            table.insert(byLine[recipe.skillLine], recipe)
        end
    end
    local lines = {}
    for sl in pairs(byLine) do
        lines[#lines + 1] = sl
    end
    table.sort(lines)
    for _, sl in ipairs(lines) do
        local best
        local paths = {}
        for _, recipe in ipairs(byLine[sl]) do
            ns.Market.Pause()
            local c
            for _, sink in ipairs({ "own", "neutral", "vendor" }) do
                local x = (sink == "vendor" or ctx.houses[sink]) and C.EvaluateLearn(ctx, recipe, sink)
                if x and (not c or x.learn.perDay > c.learn.perDay) then
                    c = x
                end
            end
            if c then
                local path = paths[recipe.level]
                if path == nil then
                    path = Leveling.Path(ctx, sl, ctx.professions[sl], recipe.level) or false
                    paths[recipe.level] = path
                end
                if path then
                    local total = math.max(0, path.cost) + recipe.price
                    local payback = total / c.learn.perDay
                    if not best or payback < best.learn.payback then
                        c.leveling = path
                        c.learn.total = total
                        c.learn.spend = path.spend + recipe.price
                        c.learn.payback = payback
                        c.capital = c.capital + path.spend
                        c.minutes = c.minutes + path.minutes
                        best = c
                    end
                end
            end
        end
        out[#out + 1] = best
    end
    return out
end

return Leveling
