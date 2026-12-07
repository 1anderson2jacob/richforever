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
        if c.learn and not c.learn.trainer then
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

--- Record that `kind` ("ah", "bank") stands at `pos` ({ map, x, y, name }): `faction` is the AH's
--- ("Alliance", "Horde", "Blackwater"). A reading near one already saved (same kind, faction and
--- map) updates it. `places` is the saved table (ForeverAHPlannerDB.places). Returns the place
--- and whether it's new.
function Travel.Record(places, kind, faction, pos, now)
    if not (pos and pos.map and pos.x and pos.y) then
        return nil, false
    end
    places[kind] = places[kind] or {}
    local list = places[kind]
    for _, p in ipairs(list) do
        if p.faction == faction and p.map == pos.map and math.abs(p.x - pos.x) <= Travel.SAME_PLACE
            and math.abs(p.y - pos.y) <= Travel.SAME_PLACE then
            p.x, p.y, p.at = pos.x, pos.y, now
            p.name = pos.name or p.name
            return p, false
        end
    end
    local p = { faction = faction, map = pos.map, x = pos.x, y = pos.y, name = pos.name, at = now }
    list[#list + 1] = p
    return p, true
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
