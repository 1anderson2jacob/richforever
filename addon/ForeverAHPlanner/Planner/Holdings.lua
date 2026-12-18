-- What a character holds and can craft (phase 2c): item counts from bags, bank and mailbox,
-- professions, known recipes and their cooldowns. Core/Detect.lua reads the game through
-- Compat and saves the readings per character; this file tallies and merges them and turns
-- them into what the planner and /fahp status need. Pure Lua 5.1 (no WoW API).

local _, ns = ...
ns = ns or {}

local Holdings = {}
ns.Holdings = Holdings

-- Item classes plans may sell as they are (decided with the user 3 Dec 2026): trade goods and
-- consumables, never gear, recipes, containers or quest items. Enum.ItemClass: 0 Consumable,
-- 3 Gem, 5 Reagent, 7 Tradegoods. Soulbound units never count.
Holdings.SELLABLE_CLASSES = { [0] = true, [3] = true, [5] = true, [7] = true }
-- Gear plans may sell too when a recipe makes it (the user, 18 Dec 2026: Red Linen Vests left from
-- leveling were in no plan, though leveling counted their resale). Gear you found stays yours.
-- Enum.ItemClass: 2 Weapon, 4 Armor.
Holdings.CRAFTED_GEAR_CLASSES = { [2] = true, [4] = true }

-- Where held items are, in the order /fahp held lists them.
Holdings.PLACES = { "bags", "bank", "mail", "warband" }
Holdings.PLACE_NAMES = { bags = "bags", bank = "bank", mail = "mailbox", warband = "warband bank" }

--- Item key for a slot: from its link (random suffixes, caged pets), else the item id.
local function slotKey(s)
    local key = s.link and ns.Scan and ns.Scan.KeyFromLink(s.link, s.itemId)
    return key or (s.itemId and tostring(s.itemId))
end

--- Tally slot readings { itemId, link, count, bound, class } into { [key] = { n, b, c } }:
--- units, soulbound units, item class (nil when the client didn't say).
function Holdings.Tally(slots)
    local items = {}
    for _, s in ipairs(slots) do
        local key = slotKey(s)
        if key and (s.count or 0) > 0 then
            local e = items[key]
            if not e then
                e = { n = 0, b = 0, c = s.class }
                items[key] = e
            end
            e.n = e.n + s.count
            if s.bound then
                e.b = e.b + s.count
            end
        end
    end
    return items
end

--- Everything a character holds: { [key] = { n, b, c, bags, bank, mail, warband } }, units per
--- place. `state` is the character's saved state (bags, bank, mail: { at, items }); `warband`
--- the account bank's ({ at, items }) or nil. `use` (optional, the settings tab): { [place] = true }
--- for the places to count; nil counts them all.
function Holdings.Merge(state, warband, use)
    local all = {}
    local sources = { bags = state.bags, bank = state.bank, mail = state.mail, warband = warband }
    for _, place in ipairs(Holdings.PLACES) do
        local src = (not use or use[place]) and sources[place]
        for key, e in pairs(src and src.items or {}) do
            local m = all[key]
            if not m then
                m = { n = 0, b = 0, c = e.c }
                all[key] = m
            end
            m.n = m.n + e.n
            m.b = m.b + (e.b or 0)
            m.c = m.c or e.c
            m[place] = (m[place] or 0) + e.n
        end
    end
    return all
end

--- What you hold that may serve as a recipe's tool (Candidates.MissingTools): { [itemId] = place }
--- for every item in your bags, bank or warband bank ("bags" when any are there, else "bank" or
--- "warband"), whatever the settings tab says: those switches are about selling and using up what
--- you hold, and a tool is neither (the user, 17 Dec 2026).
function Holdings.Tools(state, warband)
    local tools = {}
    for key, e in pairs(Holdings.Merge(state, warband, { bags = true, bank = true, warband = true })) do
        local id = tonumber(key)
        if id and e.n > 0 then
            tools[id] = (e.bags or 0) > 0 and "bags" or (e.bank or 0) > 0 and "bank" or "warband"
        end
    end
    return tools
end

local toolItemsOf = setmetatable({}, { __mode = "k" }) -- data file -> its tool item ids

--- Every item id that serves as some recipe's tool in data file `data` (worked out once per file).
function Holdings.ToolItems(data)
    local list = toolItemsOf[data]
    if list then
        return list
    end
    list = {}
    local seen = {}
    local at
    for i, name in ipairs(data and data.recipeFields or {}) do
        if name == "tools" then
            at = i
        end
    end
    for _, row in pairs(at and data.recipes or {}) do
        for _, items in ipairs(row[at] or {}) do
            for _, id in ipairs(items) do
                if not seen[id] then
                    seen[id] = true
                    list[#list + 1] = id
                end
            end
        end
    end
    table.sort(list)
    toolItemsOf[data] = list
    return list
end

--- Units of a held entry that plans may sell as they are: unbound trade goods and consumables,
--- and unbound weapons and armor when `crafted` (a recipe makes the item: Holdings.Crafted).
function Holdings.Sellable(e, crafted)
    if not (e and e.c and (Holdings.SELLABLE_CLASSES[e.c] or (crafted and Holdings.CRAFTED_GEAR_CLASSES[e.c]))) then
        return 0
    end
    return math.max(0, e.n - (e.b or 0))
end

local craftedOf = setmetatable({}, { __mode = "k" }) -- data file -> { [itemId] = true }

--- Whether a recipe in data file `data` makes the item of `key` ("id" or "id:bonus").
function Holdings.Crafted(data, key)
    if not (data and data.recipes) then
        return false
    end
    local index = craftedOf[data]
    if not index then
        index = {}
        local at
        for i, name in ipairs(data.recipeFields or {}) do
            if name == "item" then
                at = i
            end
        end
        for _, row in pairs(at and data.recipes or {}) do
            local item = row[at]
            if item and item > 0 then
                index[item] = true
            end
        end
        craftedOf[data] = index
    end
    return index[tonumber(string.match(key, "^(%d+)"))] == true
end

--- Totals of a place's items: kinds, units.
function Holdings.Count(items)
    local kinds, units = 0, 0
    for _, e in pairs(items or {}) do
        kinds = kinds + 1
        units = units + e.n
    end
    return kinds, units
end

--- Whether two tallies ({ [key] = { n, b, c } }, nil for none) hold the same: a bag event that
--- moved items between slots changes nothing plans use, so Detect doesn't count it as new.
function Holdings.SameItems(a, b)
    a, b = a or {}, b or {}
    for key, e in pairs(a) do
        local f = b[key]
        if not (f and f.n == e.n and f.b == e.b and f.c == e.c) then
            return false
        end
    end
    for key in pairs(b) do
        if not a[key] then
            return false
        end
    end
    return true
end

--- Whether two profession lists ({ name, skillLine, rank, max }, in slot order; nil for none)
--- are the same: SKILL_LINES_CHANGED fires on weapon and defense skill-ups too.
function Holdings.SameProfessions(a, b)
    a, b = a or {}, b or {}
    if #a ~= #b then
        return false
    end
    for i, p in ipairs(a) do
        local q = b[i]
        if not (p.name == q.name and p.skillLine == q.skillLine and p.rank == q.rank and p.max == q.max) then
            return false
        end
    end
    return true
end

--- Held items worth selling as they are, most valuable first: { key, units, value (per unit),
--- total, e }, valued at the house's market value (Market.View's `value`; 0 when it has no
--- market). Also returns the number of kinds held that plans won't sell as they are. `data`
--- (the data file) lets crafted gear count (Holdings.Sellable).
function Holdings.ForSale(held, fields, house, data)
    local list, other = {}, 0
    for key, e in pairs(held) do
        local units = Holdings.Sellable(e, Holdings.Crafted(data, key))
        if units > 0 then
            local view = ns.Market.View(fields, house, key)
            local value = view and view.value or 0
            list[#list + 1] = { key = key, units = units, value = value, total = units * value, e = e }
        else
            other = other + 1
        end
    end
    table.sort(list, function(a, b)
        if a.total ~= b.total then
            return a.total > b.total
        end
        return a.key < b.key
    end)
    return list, other
end

--- A recipe from the data file as named fields ({ item, qty, reagents, skillLine, yellow, gray,
--- cooldown, cdCategory }), or nil. Keyed by the spell id the client uses.
function Holdings.Recipe(data, spellId)
    local row = data and data.recipes and data.recipes[tostring(spellId)]
    if not row then
        return nil
    end
    local r = {}
    for i, name in ipairs(data.recipeFields or {}) do
        r[name] = row[i]
    end
    return r
end

--- The character's known recipes as a set { [spellId] = true }, over every profession read.
function Holdings.Known(state)
    local known = {}
    for _, prof in pairs(state.recipes or {}) do
        for _, id in ipairs(prof.ids or {}) do
            known[id] = true
        end
    end
    return known
end

--- Skill per profession whose known recipes have been read ({ [skillLine] = rank }): only then
--- is "not known" certain, so only those professions get recipes to learn (2d part 2). The rank
--- is the later of the profession window's reading and the skill list's (Detect reads both).
--- Second value: each one's current maximum ({ [skillLine] = max }, the rank trained).
function Holdings.ProfessionRanks(state)
    local ranks, maxes = {}, {}
    for skillLine, read in pairs(state.recipes or {}) do
        local sl = tonumber(skillLine)
        ranks[sl] = tonumber(read.rank) or 0
        maxes[sl] = tonumber(read.max) or ranks[sl]
    end
    for _, p in ipairs(state.professions and state.professions.list or {}) do
        local sl = tonumber(p.skillLine)
        if sl and ranks[sl] and tonumber(p.rank) then
            ranks[sl] = math.max(ranks[sl], tonumber(p.rank))
            maxes[sl] = math.max(maxes[sl] or 0, tonumber(p.max) or 0)
        end
    end
    return ranks, maxes
end

--- Record a profession window's reading: { skillLine, name, rank, max, known = { spell ids } }.
--- Replaces that profession's list. Returns how many of the known recipes the data file has.
function Holdings.SaveRecipes(state, data, reading, now)
    state.recipes = state.recipes or {}
    local ids, inFile = {}, 0
    for i, id in ipairs(reading.known) do
        ids[i] = id
        if data and data.recipes and data.recipes[tostring(id)] then
            inFile = inFile + 1
        end
    end
    table.sort(ids)
    state.recipes[tostring(reading.skillLine)] = { name = reading.name, at = now, ids = ids, rank = reading.rank,
        max = reading.max, inFile = inFile }
    return inFile
end

--- Known recipes from the spell API (`isKnown(spellId)`: true, false, or nil when the client
--- can't say), read when plans, /fahp status and /fahp recipes use them, so no profession
--- window is needed: for each profession you have that crafts, the data file's recipes in it
--- you know. A window's reading keeps the ids the data file doesn't have (only the data file's
--- are asked about), and its name, rank and max. Returns true when a list changed.
function Holdings.ReadKnownSpells(state, data, isKnown, now)
    local col
    for i, name in ipairs(data and data.recipeFields or {}) do
        if name == "skillLine" then
            col = i
        end
    end
    local mine = {}
    for _, p in ipairs(state.professions and state.professions.list or {}) do
        if tonumber(p.skillLine) then
            mine[tonumber(p.skillLine)] = p
        end
    end
    if not (col and next(mine)) then
        return false
    end
    local found = {}
    for key, row in pairs(data.recipes or {}) do
        local sl, id = row[col], tonumber(key)
        if id and mine[sl] then
            local known = isKnown(id)
            if known == nil then
                return false -- nothing saved: the client can't say
            end
            found[sl] = found[sl] or {}
            if known then
                found[sl][#found[sl] + 1] = id
            end
        end
    end
    state.recipes = state.recipes or {}
    local changed = false
    for sl, ids in pairs(found) do -- professions that craft (have recipes in the data file)
        local key, p = tostring(sl), mine[sl]
        local old = state.recipes[key]
        local inFile = #ids
        for _, id in ipairs(old and old.ids or {}) do
            if not data.recipes[tostring(id)] then
                ids[#ids + 1] = id
            end
        end
        table.sort(ids)
        local same = old ~= nil and #old.ids == #ids
        for i = 1, same and #ids or 0 do
            same = same and old.ids[i] == ids[i]
        end
        changed = changed or not same
        state.recipes[key] = { name = old and old.name or p.name, at = now, ids = ids,
            rank = old and old.rank or p.rank, max = old and old.max or p.max, inFile = inFile }
    end
    return changed
end

--- Bank counts from the game, read when plans, /fahp status and /fahp recipes use them: the
--- client knows your bank away from it (checked in game 10 Dec 2026, after a relog without
--- visiting it) but only answers per item (`bankCount(itemId)`: units, or nil when it can't
--- say). So it's asked about the last bank reading's items and your known recipes' reagents: a
--- withdrawal, or a reagent deposited while the addon was off, counts; anything else deposited
--- shows at your next bank visit, or after the next login (`extra`: more item ids to ask about,
--- Detect.SweepBank's every item in the data file). Variant keys (bonus ids, pets) keep the
--- reading's count; a new item's class comes from `classOf(itemId)`. Returns true when a count
--- changed.
function Holdings.RefreshBank(state, data, bankCount, classOf, now, extra)
    local old = state.bank and state.bank.items or {}
    local ask = {}
    for _, id in ipairs(extra or {}) do
        ask[id] = true
    end
    for key in pairs(old) do
        if tonumber(key) then
            ask[tonumber(key)] = true
        end
    end
    for id in pairs(Holdings.Known(state)) do
        local r = Holdings.Recipe(data, id)
        for item in pairs(r and r.reagents or {}) do
            if tonumber(item) then
                ask[tonumber(item)] = true
            end
        end
    end
    -- Tools (Holdings.Tools): about twenty items, asked about whatever you know.
    for _, id in ipairs(Holdings.ToolItems(data)) do
        ask[id] = true
    end
    local items, changed = {}, false
    for key, e in pairs(old) do
        if not tonumber(key) then
            items[key] = e
        end
    end
    for id in pairs(ask) do
        local n = bankCount(id)
        if n == nil then
            return false -- nothing saved: the client can't say
        end
        local key = tostring(id)
        local was = old[key]
        if n > 0 then
            items[key] = { n = n, b = math.min(was and was.b or 0, n), c = was and was.c or classOf(id) }
        end
        if (was and was.n or 0) ~= n then
            changed = true
        end
    end
    if changed then
        state.bank = { at = state.bank and state.bank.at or now, items = items }
    end
    return changed
end

--- A recipe just learned (NEW_RECIPE_LEARNED): add it to its profession's list when that list
--- has been read. Returns true when added.
function Holdings.Learned(state, data, spellId)
    local r = Holdings.Recipe(data, spellId)
    local prof = r and state.recipes and state.recipes[tostring(r.skillLine)]
    if not prof then
        return false
    end
    for _, id in ipairs(prof.ids) do
        if id == spellId then
            return false
        end
    end
    prof.ids[#prof.ids + 1] = spellId
    table.sort(prof.ids)
    prof.inFile = (prof.inFile or 0) + 1
    return true
end

--- The profession window says a recipe's cooldown has `remaining` seconds left (0 = ready).
function Holdings.SetCooldown(state, spellId, remaining, now)
    state.cooldowns = state.cooldowns or {}
    state.cooldowns[spellId] = remaining > 0 and math.floor(now + remaining) or 0
end

--- Cooldowns read without a profession window (the spell API, when plans, /fahp status and
--- /fahp recipes use them): `left(spellId)` gives a known recipe's seconds left, 0 when ready,
--- nil when the client can't say. The game's reading wins: it catches casts made while the addon
--- was off, and a saved cooldown the game says is over (a wrong length or category in the data
--- file). Returns the readings ({ spellId, left }) and how many changed what was saved (time
--- left by more than a minute, so drift doesn't rebuild plans).
function Holdings.ReadSpellCooldowns(state, data, left, now)
    local readings, changed = {}, 0
    for id in pairs(Holdings.Known(state)) do
        local r = Holdings.Recipe(data, id)
        local l = r and (r.cooldown or 0) > 0 and left(id)
        if l then
            state.cooldowns = state.cooldowns or {}
            local saved = state.cooldowns[id]
            local reading = { spellId = id, left = l }
            if l > 0 then
                local readyAt = math.floor(now + l)
                if not saved or math.abs(saved - readyAt) > 60 then
                    state.cooldowns[id] = readyAt
                    changed = changed + 1
                end
            elseif not saved or saved > now then
                state.cooldowns[id] = 0
                changed = changed + 1
            end
            readings[#readings + 1] = reading
        end
    end
    table.sort(readings, function(a, b) return a.spellId < b.spellId end)
    return readings, changed
end

--- You cast `spellId`: when it is a recipe with a cooldown, it and every known recipe sharing
--- its cooldown category (the Alchemy transmutes) are ready again after the cooldown. Returns
--- true when a cooldown started.
function Holdings.OnCast(state, data, spellId, now)
    local r = Holdings.Recipe(data, spellId)
    if not (r and (r.cooldown or 0) > 0) then
        return false
    end
    state.cooldowns = state.cooldowns or {}
    local readyAt = now + r.cooldown
    state.cooldowns[spellId] = readyAt
    if (r.cdCategory or 0) ~= 0 then
        for id in pairs(Holdings.Known(state)) do
            local other = Holdings.Recipe(data, id)
            if other and other.cdCategory == r.cdCategory then
                state.cooldowns[id] = readyAt
            end
        end
    end
    return true
end

-- Trainers (2d part 2): what each profession's trainer teaches, for how much and at what
-- skill, recorded account-wide (ForeverAHPlannerDB.trainers) when you open a trainer. Trainer
-- services carry no spell id, so they are matched to the data file's recipes by name.

--- An index of recipe names: { [name] = { spellId, ... } } for every recipe in the data file
--- whose spell `spellName(id)` names (the client's spell names, Compat.SpellName).
function Holdings.RecipeNameIndex(data, spellName)
    local index = {}
    for id in pairs(data and data.recipes or {}) do
        local spellId = tonumber(id)
        local name = spellId and spellName(spellId)
        if name then
            index[name] = index[name] or {}
            table.insert(index[name], spellId)
        end
    end
    for _, ids in pairs(index) do
        table.sort(ids)
    end
    return index
end

--- The one recipe of `skillLine` a trainer service named `sv.name` teaches, or nil (no match) and
--- whether it was unclear. 65 names in the data file belong to two recipes of one profession
--- (classic and Season of Discovery or Forever versions, 4 Dec 2026): a service the window marks
--- known ("used") is the one in `known`; otherwise the one whose yellow skill is at or just
--- above the skill the service needs. Still tied: unclear, left out rather than guessed.
local function serviceSpell(data, index, skillLine, sv, known)
    local ids = {}
    for _, id in ipairs(index[sv.name] or {}) do
        local r = Holdings.Recipe(data, id)
        if r and r.skillLine == skillLine then
            ids[#ids + 1] = { id = id, yellow = r.yellow or 0 }
        end
    end
    if #ids <= 1 then
        return ids[1] and ids[1].id, false
    end
    if sv.type == "used" and known then
        local mine = {}
        for _, e in ipairs(ids) do
            if known[e.id] then
                mine[#mine + 1] = e
            end
        end
        if #mine == 1 then
            return mine[1].id, false
        end
    end
    local best, tie
    for _, e in ipairs(ids) do
        if e.yellow >= (sv.level or 0) then
            if not best or e.yellow < best.yellow then
                best, tie = e, false
            elseif e.yellow == best.yellow then
                tie = true
            end
        end
    end
    if best and not tie then
        return best.id, false
    end
    return nil, true
end

--- Record a trainer's services (Compat.TrainerServices) in `trainers` (account-wide, keyed by
--- skill line). The profession is the one most of the matched recipes belong to; a name shared
--- by recipes of several professions takes that one. A reading adds to what earlier visits saw
--- (another city's trainer may list more). A profession rank (the "step" service, or a service
--- named after the profession it needs, as rank spells are) is kept per rank in `ranks`
--- ({ [tier] = { cost, skill, level (character) } }, Ranks.TierOfService) and listed in the
--- result's `ranks`. `known` ({ [spellId] = true }, optional) settles names
--- two recipes share. Returns { skillLine, name, matched, unmatched = { names }, unclear =
--- { names }, ranks = { { tier, cost } } }, or nil when nothing matched (a class trainer, a profession without recipes in the
--- data file).
function Holdings.SaveTrainer(trainers, data, reading, index, now, known)
    local votes, best, bestVotes = {}, nil, 0
    for _, sv in ipairs(reading.services) do
        for _, id in ipairs(index[sv.name] or {}) do
            local r = Holdings.Recipe(data, id)
            if r then
                votes[r.skillLine] = (votes[r.skillLine] or 0) + 1
                if votes[r.skillLine] > bestVotes then
                    best, bestVotes = r.skillLine, votes[r.skillLine]
                end
            end
        end
    end
    if not best then
        return nil
    end
    local t = trainers[best] or { recipes = {} }
    trainers[best] = t
    t.at = now
    local matched, unmatched, unclear, ranks = 0, {}, {}, {}
    for _, sv in ipairs(reading.services) do
        local spellId, isUnclear = serviceSpell(data, index, best, sv, known)
        if spellId then
            t.recipes[spellId] = { cost = sv.cost, level = sv.level }
            matched = matched + 1
            t.name = t.name or sv.skill
        elseif sv.step or (sv.skill and sv.name == sv.skill) then
            local tier = ns.Ranks.TierOfService(sv)
            t.ranks = t.ranks or {}
            t.ranks[tier] = { cost = sv.cost, skill = sv.level, level = sv.charLevel }
            ranks[#ranks + 1] = { tier = tier, cost = sv.cost }
        elseif isUnclear then
            unclear[#unclear + 1] = sv.name
        else
            unmatched[#unmatched + 1] = sv.name
        end
    end
    return { skillLine = best, name = t.name, matched = matched, unmatched = unmatched, unclear = unclear,
        ranks = ranks }
end

--- Rank costs recorded at trainers: { [skillLine] = { [tier] = copper } }. Readings from before
--- ranks were kept per tier (`rank` = { name, cost, level }) count by the skill they need.
function Holdings.RankCosts(trainers)
    local out = {}
    for skillLine, t in pairs(trainers or {}) do
        local costs = {}
        if t.rank and t.rank.cost then
            costs[ns.Ranks.TierOfService({ level = t.rank.level })] = t.rank.cost
        end
        for tier, e in pairs(t.ranks or {}) do
            costs[tier] = e.cost
        end
        if next(costs) then
            out[tonumber(skillLine) or skillLine] = costs
        end
    end
    return out
end

--- Every recipe recorded at a trainer: { [spellId] = { cost, level } } (the cheapest, when two
--- professions' trainers listed the same spell).
function Holdings.TrainerRecipes(trainers)
    local out = {}
    for _, t in pairs(trainers or {}) do
        for spellId, e in pairs(t.recipes or {}) do
            if not out[spellId] or e.cost < out[spellId].cost then
                out[spellId] = { cost = e.cost, level = e.level }
            end
        end
    end
    return out
end

--- Record one craft for checking the skill-up formula (Planner/Leveling.lua): its predicted
--- chance and whether the skill rose. `log` is { [bucket] = { casts, ups, predicted } }, the
--- bucket the predicted chance in tenths (0..10, 10 = certain).
function Holdings.LogSkillUp(log, chance, up)
    local b = math.floor(chance * 10 + 1e-9)
    local e = log[b] or { casts = 0, ups = 0, predicted = 0 }
    log[b] = e
    e.casts = e.casts + 1
    e.ups = e.ups + (up and 1 or 0)
    e.predicted = e.predicted + chance
end

--- Known recipes with a cooldown: { spellId, item (made), cooldown (s), readyAt (nil: unknown),
--- left (s, 0 = ready; nil: unknown) }, soonest ready first.
function Holdings.Cooldowns(state, data, now)
    local list = {}
    for id in pairs(Holdings.Known(state)) do
        local r = Holdings.Recipe(data, id)
        if r and (r.cooldown or 0) > 0 then
            local readyAt = state.cooldowns and state.cooldowns[id]
            list[#list + 1] = { spellId = id, item = r.item, cooldown = r.cooldown, readyAt = readyAt,
                left = readyAt and math.max(0, readyAt - now) or nil }
        end
    end
    table.sort(list, function(a, b)
        local la, lb = a.left or math.huge, b.left or math.huge
        if la ~= lb then
            return la < lb
        end
        return a.spellId < b.spellId
    end)
    return list
end

return Holdings
