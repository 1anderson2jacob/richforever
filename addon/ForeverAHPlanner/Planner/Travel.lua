-- Where plans go and how long it takes (docs/spec.md, "Location-aware planning"): the auction
-- houses (and banks) you've used, recorded where you stood; route shapes, the order a plan
-- visits your faction's AH and a Blackwater one; and each shape's travel minutes, from Shortest
-- Path Forever's estimates (Core.lua measures them; env.travel) or, without them, the settings
-- tab's Blackwater round trip. Pure Lua 5.1 (no WoW API).

local _, ns = ...
ns = ns or {}

local Travel = {}
ns.Travel = Travel

-- The orders a plan may visit the two kinds of AH in (the user, 7 Dec 2026: starting at your
-- faction's AH is no rule; next to Gadgetzan, Blackwater first is quicker). Earlier shapes win
-- ties. A shape's plan may leave a visit unused; Travel.Trim drops it.
Travel.SHAPES = {
    { "own" },
    { "neutral" },
    { "own", "neutral" },
    { "neutral", "own" },
    { "own", "neutral", "own" },
    { "neutral", "own", "neutral" },
}

-- Two readings of one place are the same place when on the same map and this close (a map's
-- width is 1): a city's auctioneers stand together, a few hundredths apart.
Travel.SAME_PLACE = 0.05

--- Where action `c` buys and where it sells, as house sides ("own", "neutral") or nil: a flip
--- or arbitrage buys at its source; a craft buys its AH reagents (and an AH recipe) at your
--- faction's AH; held items buy nothing. Vendor sales sell anywhere.
function Travel.Sides(c)
    local buy
    if c.src == "own" or c.src == "neutral" then
        buy = c.src
    elseif c.kind == "craft" then
        if c.learn and ns.Candidates.FromAH(c.learn) then
            buy = "own"
        end
        for _, g in ipairs(c.reagents or {}) do
            if (g.ah or 0) > 0 then
                buy = "own"
            end
        end
    end
    local sell = (c.sink == "own" or c.sink == "neutral") and c.sink or nil
    return buy, sell
end

--- The visits (indices into `sides`) where action `c` buys and sells: the earliest visit of its
--- buy side, then the earliest of its sell side at or after it. Returns false when `sides` has
--- no such order (an arbitrage from Blackwater to your AH on "own, neutral"); nil, nil when the
--- action needs neither house.
function Travel.Assign(sides, c)
    local buy, sell = Travel.Sides(c)
    local b, s
    if buy then
        for i, side in ipairs(sides) do
            if side == buy then
                b = i
                break
            end
        end
        if not b then
            return false
        end
    end
    if sell then
        for i = b or 1, #sides do
            if sides[i] == sell then
                s = i
                break
            end
        end
        if not s then
            return false
        end
    end
    return b, s
end

--- Whether action `c` can be done on a route visiting `sides` in order.
function Travel.Fits(sides, c)
    return Travel.Assign(sides, c) ~= false
end

--- The places of one side: env.travel's recorded ones, or one unplaced stand-in.
local function placesOf(env, side)
    local list = {}
    for _, p in ipairs(env.travel and env.travel.places or {}) do
        if p.side == side then
            list[#list + 1] = p
        end
    end
    if #list == 0 then
        list[1] = { side = side }
    end
    return list
end

--- Minutes from place `from` (nil: where you stand) to place `to`, and whether that was
--- estimated. Without an estimate (no Shortest Path Forever, a place not recorded yet, or it
--- couldn't say), the settings tab's round trip is charged on the way to Blackwater and nothing
--- else: today's model, where plans start at your faction's AH.
function Travel.Leg(env, from, to)
    local t = env.travel
    if t and to.id then
        local minutes
        if from == nil then
            minutes = t.here and t.here[to.id]
        elseif from.id then
            minutes = t.between and t.between[from.id] and t.between[from.id][to.id]
        end
        if minutes then
            return minutes, true
        end
    end
    if to.side == "neutral" and (from == nil or from.side == "own") then
        return env.travelMinutes or ns.Plans.TRAVEL_MINUTES, false
    end
    return 0, false
end

--- The quickest way to visit `sides` in order from where you stand: a place per visit (the
--- nearest AH of that kind isn't always the one on the quickest route), each leg's minutes.
--- Returns { sides, stops = { { side, id, name, minutes, estimated } }, minutes }.
function Travel.Route(env, sides)
    local best
    local stops, total = {}, 0
    local function walk(i, from)
        if i > #sides then
            if not best or total < best.minutes then
                local copy = {}
                for k, s in ipairs(stops) do
                    copy[k] = s
                end
                best = { sides = sides, stops = copy, minutes = total }
            end
            return
        end
        for _, p in ipairs(placesOf(env, sides[i])) do
            local minutes, estimated = Travel.Leg(env, from, p)
            stops[i] = { side = sides[i], id = p.id, name = p.name, minutes = minutes, estimated = estimated }
            total = total + minutes
            walk(i + 1, p)
            total = total - minutes
            stops[i] = nil
        end
    end
    walk(1, nil)
    return best
end

--- The visits of `sides` that `actions` use, in order, with neighbours of one side merged (on
--- "own, neutral, own" with nothing at Blackwater, that's "own").
function Travel.Trim(sides, actions)
    local used = {}
    for _, c in ipairs(actions) do
        local b, s = Travel.Assign(sides, c)
        if b then
            used[b] = true
        end
        if s then
            used[s] = true
        end
    end
    local out = {}
    for i, side in ipairs(sides) do
        if used[i] and out[#out] ~= side then
            out[#out + 1] = side
        end
    end
    return out
end

--- The shapes worth trying: your faction's AH only without a Blackwater house.
function Travel.Shapes(env)
    if not env.neutral then
        return { Travel.SHAPES[1] }
    end
    return Travel.SHAPES
end

--- The quickest route on which all of `actions` can be done (Travel.Trim'd; no visits when
--- none needs a house).
function Travel.Cheapest(env, actions)
    local best
    for _, shape in ipairs(Travel.Shapes(env)) do
        local fits = true
        for _, c in ipairs(actions) do
            if not Travel.Fits(shape, c) then
                fits = false
                break
            end
        end
        if fits then
            local route = Travel.Route(env, Travel.Trim(shape, actions))
            if not best or route.minutes < best.minutes then
                best = route
            end
        end
    end
    return best or Travel.Route(env, {})
end

-- Recording places ----------------------------------------------------------------------------

--- Record that `kind` ("ah", "bank", "merchant", "trainer") stands at `pos` ({ map, x, y, name }):
--- `faction` is an AH's ("Alliance", "Horde", "Blackwater"); `extra` is copied in (a merchant's
--- `npc` and `items` ({ [itemId] = price }), a trainer's `npc` and `skillLine`). A reading near
--- one already saved (same kind, faction, NPC and map) updates it. `places` is the saved table
--- (ForeverAHPlannerDB.places). Returns the place and whether it's new.
function Travel.Record(places, kind, faction, pos, now, extra)
    if not (pos and pos.map and pos.x and pos.y) then
        return nil, false
    end
    places[kind] = places[kind] or {}
    local list = places[kind]
    local npc = extra and extra.npc
    local found
    for _, p in ipairs(list) do
        if p.faction == faction and p.npc == npc and p.map == pos.map and math.abs(p.x - pos.x) <= Travel.SAME_PLACE
            and math.abs(p.y - pos.y) <= Travel.SAME_PLACE then
            found = p
            break
        end
    end
    local p = found or { faction = faction }
    p.map, p.x, p.y, p.at = pos.map, pos.x, pos.y, now
    p.name = pos.name or p.name
    for k, v in pairs(extra or {}) do
        p[k] = v
    end
    if not found then
        list[#list + 1] = p
    end
    return p, not found
end

--- The auction houses a character of `faction` can plan with, as env.travel's places: { id,
--- side ("own" or "neutral"), name, map, x, y }. Ids are stable while the saved list is.
function Travel.AuctionPlaces(places, faction)
    local out = {}
    for i, p in ipairs(places and places.ah or {}) do
        local side = (p.faction == "Blackwater" and "neutral") or (p.faction == faction and "own") or nil
        if side then
            out[#out + 1] = { id = "ah" .. i, side = side, name = p.name, map = p.map, x = p.x, y = p.y }
        end
    end
    return out
end

-- Placing steps (Part B) ---------------------------------------------------------------------

-- A place this close (minutes, by Shortest Path Forever) to where you are needs no trip step:
-- a city's bank, vendors and trainers around its AH. Without an estimate, the same map within
-- NEAR_MAP of each other counts.
Travel.NEAR_MINUTES = 2
Travel.NEAR_MAP = 0.08

--- Minutes from `from` to `to` (places with map, x, y; `from` nil: where you stand), and whether
--- estimated: env.travel.estimate (Core asks Shortest Path Forever), else nil.
function Travel.Minutes(env, from, to)
    local estimate = env.travel and env.travel.estimate
    if estimate and to and to.map then
        local minutes = estimate(from, to)
        if minutes then
            return minutes, true
        end
    end
    return nil, false
end

--- Whether `to` is close enough to `from` to need no trip; nil `from` (where you stood when the
--- plan was made) without an estimate counts as near: the plan doesn't know better.
function Travel.Near(env, from, to)
    local minutes = Travel.Minutes(env, from, to)
    if minutes then
        return minutes <= Travel.NEAR_MINUTES
    elseif not from then
        return true
    end
    return from.map == to.map and math.abs(from.x - to.x) <= Travel.NEAR_MAP
        and math.abs(from.y - to.y) <= Travel.NEAR_MAP
end

--- Where `step` must be done, beyond an AH: its kind ("vendor", "trainer", "bank") and the
--- recorded places that would do (env.places), or nil when it can be done anywhere or no place
--- that would do is recorded (then it's laid out as before).
--- Recorded merchants selling `itemId`.
local function sellersOf(env, itemId)
    local list = {}
    for _, p in ipairs(env.places and env.places.merchant or {}) do
        if p.items and itemId and p.items[itemId] then
            list[#list + 1] = p
        end
    end
    return list
end

--- Recorded trainers of profession `skillLine`.
local function trainersOf(env, skillLine)
    local list = {}
    for _, p in ipairs(env.places and env.places.trainer or {}) do
        if skillLine and p.skillLine == skillLine then
            list[#list + 1] = p
        end
    end
    return list
end

function Travel.Needs(env, step)
    local kind, list = nil, {}
    if step.type == "vendorbuy" or (step.type == "rank" and step.where == "vendor") then
        kind, list = "vendor", sellersOf(env, step.itemId)
    elseif step.type == "train" or (step.type == "rank" and step.where == "trainer") then
        kind, list = "trainer", trainersOf(env, step.skillLine)
        if step.named then
            -- Only some trainers teach it (the recipe sources name them): that one, if recorded.
            local named = {}
            for _, p in ipairs(list) do
                if p.npc == step.npc then
                    named[#named + 1] = p
                end
            end
            list = named
        end
    elseif step.type == "collect" and step.where == "bank" then
        kind, list = "bank", env.places and env.places.bank or {}
    end
    -- A trainer not recorded yet still means going somewhere (an empty list): the step gets an
    -- untimed trip to "your <profession> trainer" (the user, 7 Dec 2026: a Train step with no
    -- place read as taught by the trainer before it); so does a vendor the recipe sources name
    -- (`named`: "Alchemist Pestlezugg in Tanaris", the user's choice 11 Dec 2026).
    if kind and (#list > 0 or kind == "trainer" or step.named) then
        return kind, list
    end
    return nil
end

--- The middle of zone `zone` ({ map, x, y, name }), when the client knows it (env.zonePlace), or nil.
function Travel.ZonePlace(env, zone)
    return zone and env.zonePlace and env.zonePlace(zone) or nil
end

--- Where a learn entry's NPC is: a recorded merchant selling its recipe item, else the middle of
--- the zone the recipe sources name; nil when neither is known.
function Travel.WhereToLearn(env, l)
    return sellersOf(env, l.itemId)[1] or Travel.ZonePlace(env, l.zone)
end

--- Where a trainer recipe (a learn entry) is taught: the named trainer if recorded, else the
--- middle of its zone; for "any trainer", the first recorded trainer of the profession. Nil when
--- none is known.
function Travel.WhereToTrain(env, l)
    local list = trainersOf(env, l.skillLine)
    if l.npc then
        for _, p in ipairs(list) do
            if p.npc == l.npc then
                return p
            end
        end
        return Travel.ZonePlace(env, l.zone)
    end
    return list[1]
end

--- The recorded AH of `side` ("own", "neutral") nearest where you stand, or nil.
function Travel.NearestAuction(env, side)
    local list = {}
    for _, p in ipairs(env.travel and env.travel.places or {}) do
        if p.side == side then
            list[#list + 1] = p
        end
    end
    local best, bestMinutes
    for _, p in ipairs(list) do
        local minutes = Travel.Minutes(env, nil, p)
        if minutes and (not bestMinutes or minutes < bestMinutes) then
            best, bestMinutes = p, minutes
        end
    end
    return best
end

--- `list` reordered nearest first from where you stand, each next one nearest to the one
--- before (by estimate); `placeOf(e)` is where an entry is. Entries whose place or time isn't
--- known keep their order, after the rest. Without travel estimates the list is unchanged.
function Travel.NearestFirst(env, list, placeOf)
    if not (env.travel and env.travel.estimate) or #list < 2 then
        return list
    end
    local left, out, unknown = {}, {}, {}
    for _, e in ipairs(list) do
        local p = placeOf(e)
        if p and Travel.Minutes(env, nil, p) then
            left[#left + 1] = { e = e, p = p }
        else
            unknown[#unknown + 1] = e
        end
    end
    local from
    while #left > 0 do
        local bestI, bestMinutes
        for i, x in ipairs(left) do
            local minutes = Travel.Minutes(env, from, x.p) or math.huge
            if not bestMinutes or minutes < bestMinutes then
                bestI, bestMinutes = i, minutes
            end
        end
        local x = table.remove(left, bestI)
        out[#out + 1] = x.e
        from = x.p
    end
    for _, e in ipairs(unknown) do
        out[#out + 1] = e
    end
    return out
end

--- The place of `list` quickest to reach from `from` (by estimate, else the first on `from`'s
--- map, else the first), with its minutes and whether estimated.
local function nearestOf(env, from, list)
    local best, bestMinutes
    for _, p in ipairs(list) do
        local minutes = Travel.Minutes(env, from, p)
        if minutes and (not bestMinutes or minutes < bestMinutes) then
            best, bestMinutes = p, minutes
        end
    end
    if best then
        return best, bestMinutes, true
    end
    for _, p in ipairs(list) do
        if from and p.map == from.map then
            return p, nil, false
        end
    end
    return list[1], nil, false
end

--- For a bank visit before the first AH trip: the bank quickest to reach on the way from where
--- you stand to that AH (`steps[i..]`'s first AH trip), with its minutes from you.
local function onTheWay(env, list, steps, i, byId)
    local stop
    for k = i + 1, #steps do
        local s = steps[k]
        if s.type == "travel" and (s.where == "own" or s.where == "neutral") then
            stop = s.placeId and byId[s.placeId]
            break
        end
    end
    local best, bestTotal, bestMinutes
    for _, p in ipairs(list) do
        local there = Travel.Minutes(env, nil, p)
        local on = stop and Travel.Minutes(env, p, stop) or 0
        if there and on and (not bestTotal or there + on < bestTotal) then
            best, bestTotal, bestMinutes = p, there + on, there
        end
    end
    if best then
        return best, bestMinutes, true
    end
    return nearestOf(env, stop, list)
end

--- The AH places of `side` (env.travel.places).
local function auctionsOf(env, side)
    local list = {}
    for _, p in ipairs(env.travel and env.travel.places or {}) do
        if p.side == side then
            list[#list + 1] = p
        end
    end
    return list
end

--- The trips action `c` would need on `route` (Part B), so Deadline counts them while it
--- chooses (the user, 7 Dec 2026): for a craft, to the nearest recorded seller of each vendor
--- reagent, and to its profession's trainer for a recipe learned there, when none is near the
--- stop where it's cast; there and back. { [place key] = minutes }, so a place several actions
--- need is counted once; nil when none.
function Travel.Detours(env, route, c)
    if c.kind ~= "craft" then
        return nil
    end
    local b, s = Travel.Assign(route.sides, c)
    if b == false then
        return nil
    end
    local stop = route.stops[b or s or 1]
    local from
    for _, p in ipairs(env.travel and env.travel.places or {}) do
        if stop and p.id == stop.id then
            from = p
        end
    end
    local out
    local function need(kind, list)
        if #list == 0 then
            return
        end
        for _, p in ipairs(list) do
            if Travel.Near(env, from, p) then
                return
            end
        end
        local p, minutes = nearestOf(env, from, list)
        if minutes then
            out = out or {}
            out[string.format("%s:%s:%s:%.2f:%.2f", kind, tostring(p.npc), tostring(p.map), p.x or 0, p.y or 0)] =
                2 * minutes
        end
    end
    for _, g in ipairs(c.reagents or {}) do
        if (g.vendor or 0) > 0 then
            need("vendor", sellersOf(env, g.itemId))
        end
    end
    if c.learn and c.learn.trainer then
        need("trainer", trainersOf(env, c.learn.skillLine))
    elseif c.learn and c.learn.how == "vendor" then
        need("vendor", sellersOf(env, c.learn.itemId))
    end
    return out
end

--- Put the plan's vendor, trainer and bank steps where they're done (location-aware planning,
--- Part B): walking the steps in order from where you stand, each such step goes to the
--- recorded place that would do quickest to reach. One near where you are gets the place's name
--- (`npc`, `place`); one further away, and always a bank or trainer, gets a trip step before it (`detour`),
--- and an AH step after it a trip back to the nearest AH of that side. AH trips are re-timed from a detour. `plan`'s
--- steps (their `depends` too) and minutes are updated. Plans without recorded places are
--- unchanged.
function Travel.PlaceSteps(env, plan)
    local steps = plan.steps
    if not steps or #steps == 0 then
        return
    end
    local byId = {}
    for _, p in ipairs(env.travel and env.travel.places or {}) do
        byId[p.id] = p
    end
    local out, newIndex = {}, {}
    local here -- where you'd be: nil until the first trip
    local away = false -- at a vendor, trainer or bank that isn't by an AH
    local LOST = {} -- `here` after a trip to a trainer not recorded yet: somewhere unknown
    local unknownAt -- that trainer's skill line, while you're there
    local before, after = 0, 0
    local function add(s)
        out[#out + 1] = s
    end
    for i, s in ipairs(steps) do
        local kind, list = Travel.Needs(env, s)
        if s.type == "travel" and (s.where == "own" or s.where == "neutral") then
            before = before + (s.minutes or 0)
            local stop = s.placeId and byId[s.placeId]
            if not stop then
                -- A plan without a route (Investments, Leveling): the nearest AH of that side.
                stop = nearestOf(env, here, auctionsOf(env, s.where))
                if stop then
                    s.place, s.placeId = s.place or stop.name, stop.id
                    if not s.minutes then
                        local minutes, estimated = Travel.Minutes(env, here, stop)
                        s.minutes, s.estimated = minutes, estimated or nil
                    end
                end
            end
            if here == LOST then
                s.minutes, s.estimated = nil, nil -- from somewhere unknown
            elseif away and stop then
                local minutes, estimated = Travel.Minutes(env, here, stop)
                if minutes then
                    s.minutes, s.estimated = minutes, estimated or nil
                end
            end
            here, away, unknownAt = stop or (here ~= LOST and here or nil), false, nil
            after = after + (s.minutes or 0)
        elseif kind and #list == 0 then
            -- Somewhere not recorded: your <profession> trainer, or an NPC the recipe sources name
            -- in its zone (`unknown`). The latter is timed to the zone's middle when the client
            -- knows the zone (`zone`: an estimate to the zone, the NPC's spot not recorded), and
            -- the next trip from there (11 Dec 2026: four untimed trips across the continent
            -- showed as 15 minutes of play).
            local where = s.named and (s.npc .. "@" .. tostring(s.place)) or s.skillLine
            local zone = s.named and Travel.ZonePlace(env, s.place)
            if unknownAt ~= where then
                local minutes, estimated
                if zone and here ~= LOST then
                    minutes, estimated = Travel.Minutes(env, here, zone)
                end
                add({ type = "travel", where = kind, detour = true, skillLine = s.skillLine, gold = 0, depends = {},
                    npc = s.named and s.npc or nil, place = s.named and s.place or nil, unknown = true,
                    minutes = minutes, estimated = estimated or nil, zone = minutes and true or nil })
                after = after + (minutes or 0)
                unknownAt = where
            end
            here, away = zone or LOST, true
        elseif kind then
            unknownAt = nil
            local p, minutes, estimated = nearestOf(env, here, list)
            if kind == "bank" and here == nil then
                p, minutes, estimated = onTheWay(env, list, steps, i, byId)
            end
            s.npc, s.place = p.npc, p.name
            -- Every change of place gets its trip, near or not: the bank and a trainer (the user,
            -- 7 Dec 2026, for both) and a vendor (11 Dec 2026, the user: Kendor Kabonka, half of
            -- Stormwind from the AH, was only named on his Buy step: under 2 minutes counted as
            -- "near"). Already there (a second step at the same place): no trip.
            if p ~= here then
                add({ type = "travel", where = kind, detour = true, npc = p.npc, place = p.name, minutes = minutes,
                    estimated = estimated or nil, gold = 0, depends = {} })
                after = after + (minutes or 0)
                here, away = p, true
            end
        elseif away and (s.type == "buy" or s.type == "post") and (s.where == "own" or s.where == "neutral") then
            -- Back from a detour to the nearest AH of that side.
            local p, minutes, estimated = nearestOf(env, here, auctionsOf(env, s.where))
            add({ type = "travel", where = s.where, back = true, place = p and p.name, placeId = p and p.id,
                minutes = minutes, estimated = estimated or nil, gold = 0, depends = {} })
            after = after + (minutes or 0)
            here, away = p or here, false
        end
        add(s)
        newIndex[i] = #out
    end
    if #out == #steps and after == before then
        return
    end
    for k, s in ipairs(out) do
        s.index = k
        if s.depends then
            for j, d in ipairs(s.depends) do
                s.depends[j] = newIndex[d] or d
            end
        end
    end
    plan.steps = out
    plan.minutes = (plan.minutes or 0) + after - before
    if plan.todayMinutes then
        plan.todayMinutes = plan.todayMinutes + after - before
    end
end

--- "~6 min" (estimated) or "6 min" for a leg; "under a minute" below one.
function Travel.MinutesText(minutes)
    if not minutes then
        return nil
    elseif minutes < 1 then
        return "under a minute"
    end
    return string.format("%d min", math.floor(minutes + 0.5))
end

return Travel
