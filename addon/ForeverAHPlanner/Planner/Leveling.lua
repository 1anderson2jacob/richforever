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
    local Market = ns.Market
    local own = ctx.houses.own
    local reagents, units = 0, {}
    for key, per in pairs(r.reagents or {}) do
        local s = ctx.data.static[key]
        local vendor = s and s.vendorBuy or 0
        local price
        if vendor > 0 then
            price = vendor
        else
            local it = Market.View(ctx.fields, own, key)
            price = it and it.value > 0 and it.value or nil
        end
        if not price then
            return nil
        end
        units[key] = { price = price, vendor = vendor > 0 }
        reagents = reagents + per * price
    end
    local resale = 0
    if (r.item or 0) > 0 then
        local key = tostring(r.item)
        local s = ctx.data.static[key]
        local it = Market.View(ctx.fields, own, key)
        local ah = it and math.floor(Leveling.RESALE_SHARE * it.value * (1 - (own.cut or 0))) or 0
        resale = math.max(s and s.vendorSell or 0, ah) * (r.qty or 1)
    end
    return reagents - resale, reagents, units
end

--- The recipes of profession `skillLine` a path may use: known ones, and ones a trainer or the
--- AH can teach (Candidates.Learnable's sources, at any level), each with { spellId, r, cost
--- (net per cast), learn = nil or { price, level, trainer, key, itemId } }.
local function options(ctx, skillLine)
    local H = ns.Holdings
    local list, seen = {}, {}
    local function add(spellId, learn)
        local r = H.Recipe(ctx.data, spellId)
        -- A recipe with a cooldown (the transmutes) can't be cast over and over; one needing a
        -- workstation you said not to use (settings tab) isn't counted.
        if not r or r.skillLine ~= skillLine or (r.gray or 0) <= 0 or (r.cooldown or 0) > 0
            or not ns.Candidates.Craftable(ctx, r) then
            return
        end
        local cost = Leveling.CastCost(ctx, r)
        if not cost then
            return
        end
        local e = seen[spellId]
        if e then
            if learn and e.learn and learn.price < e.learn.price then
                e.learn = learn
            end
            return
        end
        e = { spellId = spellId, r = r, cost = cost, learn = learn }
        seen[spellId] = e
        list[#list + 1] = e
    end
    for spellId in pairs(ctx.known) do
        add(spellId, nil)
    end
    for spellId, t in pairs(ctx.trainers or {}) do
        if not ctx.known[spellId] then
            add(spellId, { price = t.cost, level = t.level, trainer = true })
        end
    end
    local Market = ns.Market
    for itemKey, row in pairs(ctx.data.recipeItems or {}) do
        local spellId, level = row[1], row[2]
        if not ctx.known[spellId] then
            local it = Market.View(ctx.fields, ctx.houses.own, itemKey)
            if it and it.min > 0 and it.qty > 0 then
                add(spellId, { price = it.min, level = level, key = itemKey, itemId = Market.ItemId(itemKey) })
            end
        end
    end
    table.sort(list, function(a, b) return a.spellId < b.spellId end)
    return list
end

--- The cheapest recipe for each point from `from` to `to` among `opts` (learnable ones only from
--- their level, and only if `allowed[spellId]`), as { [skill] = { e, casts } }, and the total.
local function greedy(opts, from, to, allowed)
    local per, total = {}, 0
    for skill = from, to - 1 do
        ns.Market.Pause()
        local best, bestCost
        for _, e in ipairs(opts) do
            local usable = not e.learn or (allowed[e.spellId] and e.learn.level <= skill)
            local p = usable and Leveling.Chance(e.r, skill) or 0
            if p > 0 then
                -- A cast that makes money still costs time: never count a point as free.
                local cost = math.max(e.cost, 1) / p
                if not best or cost < bestCost then
                    best, bestCost = e, cost
                end
            end
        end
        if not best then
            return nil, skill -- no recipe gives a point here
        end
        per[skill] = { e = best, casts = 1 / Leveling.Chance(best.r, skill) }
        total = total + best.cost / Leveling.Chance(best.r, skill)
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
--- maximum }, reagents = { [key] = { units, price, vendor } } (a rank quest's items included),
--- spend (gold paid out: reagents, recipes and ranks, before any resale), minutes }, or nil and
--- the skill no recipe can pass, or nil, the highest maximum reachable and why (a rank you
--- can't gain).
function Leveling.Path(ctx, skillLine, from, to)
    to = math.min(to, from + Leveling.MAX_POINTS)
    if to <= from then
        return { skillLine = skillLine, from = from, to = from, cost = 0, casts = 0, segments = {}, learn = {},
            ranks = {}, reagents = {}, spend = 0, minutes = 0 }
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
    local allowed = {}
    for _, e in ipairs(opts) do
        if e.learn then
            allowed[e.spellId] = true
        end
    end
    local per, total = greedy(opts, from, to, allowed)
    if not per then
        return nil, total
    end
    -- Recipes to learn that no point uses are dropped at once; then the used ones that don't
    -- save more than they cost, the least useful first (each check re-plans without it).
    local used = {}
    for skill = from, to - 1 do
        used[per[skill].e] = true
    end
    for _, e in ipairs(opts) do
        if e.learn and not used[e] then
            allowed[e.spellId] = nil
        end
    end
    local changed = true
    while changed do
        changed = false
        local worst, worstGain
        for _, e in ipairs(opts) do
            if e.learn and allowed[e.spellId] then
                allowed[e.spellId] = nil
                local ok, without = greedy(opts, from, to, allowed)
                allowed[e.spellId] = true
                -- Without it the path may be impossible (greedy returns nil and the stuck skill).
                local gain = ok and (without - total - e.learn.price) or math.huge
                if gain <= 0 and (not worst or gain < worstGain) then
                    worst, worstGain = e, gain
                end
            end
        end
        if worst then
            allowed[worst.spellId] = nil
            per, total = greedy(opts, from, to, allowed)
            changed = true
        end
    end

    local path = { skillLine = skillLine, from = from, to = to, cost = 0, casts = 0, segments = {}, learn = {},
        ranks = ranks, reagents = {}, spend = 0 }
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
    for _, s in ipairs(path.segments) do
        s.casts = math.ceil(s.expected - 1e-9)
        s.itemId = (s.e.r.item or 0) > 0 and s.e.r.item or nil
        s.cost = math.floor(s.casts * s.e.cost)
        path.casts = path.casts + s.casts
        path.cost = path.cost + s.cost
        local _, _, units = Leveling.CastCost(ctx, s.e.r)
        for key, u in pairs(units) do
            local need = s.e.r.reagents[key] * s.casts
            local acc = path.reagents[key] or { units = 0, price = u.price, vendor = u.vendor }
            acc.units = acc.units + need
            path.reagents[key] = acc
        end
        if s.e.learn and not learned[s.spellId] then
            learned[s.spellId] = true
            local l = s.e.learn
            path.learn[#path.learn + 1] = { spellId = s.spellId, price = l.price, level = l.level, trainer = l.trainer,
                key = l.key, itemId = l.itemId, skillLine = skillLine, at = s.from }
            path.cost = path.cost + l.price
            path.spend = path.spend + l.price
        end
        s.e = nil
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
    for _, u in pairs(path.reagents) do
        path.spend = path.spend + u.units * u.price
    end
    local C = ns.Candidates
    path.minutes = #path.segments * C.CRAFT_SETUP_MINUTES + path.casts * C.CRAFT_MINUTES + rankMinutes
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
