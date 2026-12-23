-- Addon bootstrap: saved variables, data-file check on login, slash commands, and the bridge
-- from game state (gold, houses, settings) to the pure planner.

local ADDON_NAME, ns = ...
local Compat, DataFile = ns.Compat, ns.DataFile

local DB_VERSION = 1

local function defaults()
    return {
        version = DB_VERSION,
        -- Per character ("Name-Realm"): { ruleset, faction } seen at login, plus
        -- rulesetOverride when set with /fahp ruleset, and run: the plan being followed.
        -- Detection (Core/Detect.lua, 2c): gold, bags, bank, mail ({ at, items }), professions,
        -- recipes (per skill line { name, at, ids }), cooldowns ({ [spellId] = readyAt }).
        chars = {},
        -- warband = { at, items }: the account bank, when it has tabs (any character sees it).
        settings = {
            changeProfessions = "no", -- "no" | "alts" | "any"
            -- One play session a day: how often a short cooldown is cast, and Deadline's play
            -- time today (you Replan next session).
            timeBudgetMinutes = 60,
            -- Settings tab: the most gold Quickest and Deadline may tie up (0 = all of it). Saved
            -- before 7 Dec 2026 too, unused (the removed low-risk plan's cap; 0 then too).
            maxCapitalCopper = 0,
            minProfitCopper = 500, -- settings tab: the least profit after risk a step must make
            blackwater = true, -- settings tab: plans may travel to a Blackwater AH
            stations = true, -- settings tab: craft recipes that need a workstation (Tanning Rack, ...)
            useBank = true, -- settings tab: plans use what's in your bank (and warband bank)
            useBags = true, -- settings tab: plans use what's in your bags (and mailbox)
            riskQuickest = "high", -- Quickest: the highest risk a step may have (low | medium | high)
            riskMost = "high", -- Deadline: the same
            goldTargetCopper = 100 * 10000, -- quickest-gold target: profit to make, not a balance
            windowDays = 3, -- most-gold-by-deadline window
            travelMinutes = 8, -- round trip to a Blackwater AH from where you trade
            paybackDays = 14, -- Investments: the longest payback to suggest (2d part 2)
            levelSkillLine = 0, -- Leveling tab: the profession shown (0: the first that can level)
            levelTarget = 0, -- Leveling tab: the skill to plan to (0: its maximum)
        },
        -- AH scans per house key: { at, auctions, items, data (Planner/Scan.lua's encoding) },
        -- used while newer than the data file's snapshot of that house. scanAt: the last full
        -- scan requested (the AH allows one per 15 minutes).
        scans = {},
        -- Profession trainers seen (2d part 2), account-wide, per skill line: { name, at,
        -- recipes = { [spellId] = { cost, level } }, ranks = { [tier] = { cost, skill, level } } }
        -- (readings before 6 Dec 2026 may have one `rank` = { name, cost, level } instead).
        trainers = {},
        -- Places recorded where you stood as they opened (location-aware planning,
        -- Planner/Travel.lua): ah = { { faction ("Alliance", "Horde", "Blackwater"), map, x, y,
        -- name, at } }, bank = { ... } (no faction).
        places = {},
        -- One-time chat notices shown: { spf = true } (Shortest Path Forever not installed).
        notices = {},
    }
end

local function charState()
    local key = Compat.CharacterKey()
    local chars = ForeverAHPlannerDB.chars
    chars[key] = chars[key] or {}
    return chars[key]
end
--- This character's saved state; `run` is the plan being followed (UI/StepPanel.lua),
--- `skipped` the buys you skipped ({ ["key@house"] = when }).
ns.CharState = charState

--- The character's ruleset and where it came from: "set manually", "detected", or nil
--- (then HousesFor falls back to the file's only ruleset, if it has just one).
local function resolveRuleset()
    local override = charState().rulesetOverride
    if override then
        return override, "set manually"
    end
    local detected = DataFile.RulesetFromRules(Compat.RulesetFlags())
    if detected then
        return detected, "detected"
    end
    return nil, nil
end

local function currentHouses()
    local data = FAHP_Data
    local check = DataFile.Check(data, Compat.Now())
    if not check.ok then
        return nil, nil, check
    end
    local own, neutral, err, ruleset = DataFile.HousesFor(data, (resolveRuleset()), Compat.PlayerFaction())
    return own, neutral, check, err, ruleset
end

local function printStatus()
    local own, neutral, check, err, ruleset = currentHouses()
    if not check.ok then
        Compat.Print(DataFile.ReasonText(check.reason))
        return
    end
    local data = FAHP_Data
    local line = "Data age " .. DataFile.FormatAge(check.age)
    if check.stale then
        line = line .. " |cffff5555(stale: plans will lean on live checks)|r"
    end
    if check.learning then
        line = line .. string.format(" |cffffcc00(learning: %d of %d days)|r", data.historyDays or 0, DataFile.LEARNING_DAYS)
    end
    Compat.Print(line)
    if err == "ruleset-unknown" then
        Compat.Print("Pick your ruleset: /fahp ruleset <" .. table.concat(DataFile.Rulesets(data), "|") .. ">")
        return
    elseif err == "house-missing" then
        local wanted = resolveRuleset()
        Compat.Print(string.format(
            "%s is not in the data file. Add it to PUBLISH_HOUSES on the server, or fix the ruleset with /fahp ruleset.",
            DataFile.HouseKey(wanted or "?", Compat.PlayerFaction())))
        return
    end
    local _, source = resolveRuleset()
    local count = 0
    for _ in pairs(own.items) do
        count = count + 1
    end
    Compat.Print(string.format("House %s (id %d, ruleset %s): %d items, snapshot %s ago. Blackwater: %s.",
        DataFile.HouseKey(ruleset, Compat.PlayerFaction()), own.id, source or "only one in file", count,
        DataFile.FormatAge(Compat.Now() - own.snapshotAt), neutral and "yes" or "not in file"))
    local scans = {}
    for key, scan in pairs(ForeverAHPlannerDB.scans) do
        scans[#scans + 1] = string.format("%s %s ago (%d items)", key, DataFile.FormatAge(Compat.Now() - scan.at),
            scan.items or 0)
    end
    table.sort(scans)
    if #scans > 0 then
        Compat.Print("AH scans in use: " .. table.concat(scans, "; ") .. ".")
    end
    Compat.Print(ns.TravelStatus())
end

--- The house a scan at the open auction house belongs to: its key ("rp-alliance",
--- "rp-blackwater") and a label ("Alliance AH"), or nil and why not. `side` is "own" or
--- "neutral" (Compat.AuctionHouseSide).
function ns.ScanHouse(side)
    local _, _, check, err, ruleset = currentHouses()
    if not check.ok then
        return nil, DataFile.ReasonText(check.reason)
    elseif err == "ruleset-unknown" then
        return nil, "Pick your ruleset first: /fahp ruleset <name>"
    elseif not ruleset then
        return nil, "Your auction house is not in the data file. /fahp status shows why."
    elseif side ~= "own" and side ~= "neutral" then
        return nil, "Can't tell which auction house this is. Talk to the auctioneer again, then scan."
    end
    local faction = side == "own" and Compat.PlayerFaction() or "Neutral"
    local key = DataFile.HouseKey(ruleset, faction)
    if not FAHP_Data.houses[key] then
        return nil, key .. " is not in the data file, so a scan of it can't be used."
    end
    return key, side == "own" and (faction .. " AH") or "Blackwater AH"
end

local overlays = {} -- house key -> { at, gen, house }: the scan laid over the file, built once

--- The house the planner should use: the data file's, or the file's with the last scan's
--- listings laid over it when that scan is newer than the file's snapshot. Second value: the
--- scan's time, or nil.
local function withScan(house, key)
    local scan = house and ForeverAHPlannerDB.scans[key]
    if not (scan and scan.at > (house.snapshotAt or 0)) then
        return house, nil
    end
    local data = FAHP_Data
    local o = overlays[key]
    if not (o and o.at == scan.at and o.gen == data.generatedAt) then
        o = { at = scan.at, gen = data.generatedAt,
            house = ns.Scan.Overlay(data.itemFields, house, ns.Scan.Decode(scan.data), scan.at) }
        overlays[key] = o
    end
    return o.house, scan.at
end

--- Your faction house and Blackwater as the planner sees them (scans applied), their scan
--- times (nil = data file only), and the currentHouses status.
local function plannedHouses()
    local own, neutral, check, err, ruleset = currentHouses()
    if not check.ok or err or not own then
        return own, neutral, check, err
    end
    local ownAt, neutralAt
    own, ownAt = withScan(own, DataFile.HouseKey(ruleset, Compat.PlayerFaction()))
    neutral, neutralAt = withScan(neutral, DataFile.HouseKey(ruleset, "neutral"))
    return own, neutral, check, err, ownAt, neutralAt
end

--- When the market data behind plans was taken: the data file's time, or a later scan's.
function ns.MarketDataAt()
    local data = FAHP_Data
    local at = data and data.generatedAt
    local _, _, check, _, ownAt, neutralAt = plannedHouses()
    if check and check.ok then
        at = math.max(at or 0, ownAt or 0, neutralAt or 0)
    end
    return at
end

--- Scans older than the data file's snapshot of their house are no use: drop them.
local function pruneScans()
    local data = FAHP_Data
    if not (DataFile.Check(data, Compat.Now()).ok) then
        return
    end
    local scans = ForeverAHPlannerDB.scans
    for key, scan in pairs(scans) do
        local house = data.houses[key]
        if not house or scan.at <= (house.snapshotAt or 0) then
            scans[key] = nil
        end
    end
end

local function plural(n, word)
    return n .. " " .. word .. (n == 1 and "" or "s")
end

local function ago(at)
    return DataFile.FormatAge(Compat.Now() - at) .. " ago"
end

--- Character names without the empty realm Forever gives ("Name-" -> "Name").
local function charName(key)
    return (string.gsub(key, "%-$", ""))
end

--- Whether the data file has recipes of a profession (skill line): crafting, not gathering.
local function craftsIn(data, skillLine)
    local index
    for i, name in ipairs(data and data.recipeFields or {}) do
        if name == "skillLine" then
            index = i
        end
    end
    if not (index and skillLine) then
        return false
    end
    for _, row in pairs(data.recipes or {}) do
        if row[index] == skillLine then
            return true
        end
    end
    return false
end

--- A recipe's name for lists: its spell's name, else the item it makes, else its id.
local function recipeName(spellId)
    local name = Compat.SpellName(spellId)
    if name then
        return name
    end
    local r = ns.Holdings.Recipe(FAHP_Data, spellId)
    return r and r.item and r.item > 0 and ns.Style.ItemText(r.item) or ("recipe " .. spellId)
end

--- "Arcanite Bar ready", "Transmute: Arcanite in 23h 5m", "... (open Alchemy to read it)".
local function cooldownText(c)
    local name = recipeName(c.spellId)
    if not c.left then
        return name .. " not read yet"
    elseif c.left <= 0 then
        return name .. " ready"
    end
    return name .. " in " .. DataFile.FormatAge(c.left)
end

--- What this character holds and can craft (2c detection), for /fahp status. `own` is the
--- house plans use (for valuing what you hold), or nil.
local function holdingsLines(own)
    ns.Detect.ReadFromGame()
    local H, s, data = ns.Holdings, charState(), FAHP_Data
    local money = DataFile.FormatMoneyShort
    local lines = {}
    local parts = {}
    if s.bags then
        local kinds, units = H.Count(s.bags.items)
        parts[#parts + 1] = string.format("bags %d (%s)", units, plural(kinds, "kind"))
    end
    if s.bank then
        local kinds, units = H.Count(s.bank.items)
        parts[#parts + 1] = string.format("bank %d (%s), %s", units, plural(kinds, "kind"), ago(s.bank.at))
    else
        parts[#parts + 1] = "bank not seen yet (open it once)"
    end
    if s.mail then
        local _, units = H.Count(s.mail.items)
        parts[#parts + 1] = string.format("mailbox %s%s, %s", plural(units, "item"),
            (s.mail.money or 0) > 0 and (" and " .. money(s.mail.money)) or "", ago(s.mail.at))
    else
        parts[#parts + 1] = "mailbox not seen yet"
    end
    lines[#lines + 1] = "Held: " .. table.concat(parts, "; ") .. "."
    if own and data then
        local forSale = H.ForSale(H.Merge(s, ForeverAHPlannerDB.warband), DataFile.FieldIndex(data), own, data)
        local total = 0
        for _, f in ipairs(forSale) do
            total = total + f.total
        end
        lines[#lines + 1] = string.format("Trade goods and consumables: %s, worth about %s at your AH."
            .. " /fahp held lists them.", plural(#forSale, "kind"), money(total))
    end
    local profs = {}
    for _, p in ipairs(s.professions and s.professions.list or {}) do
        profs[#profs + 1] = string.format("%s %s/%s", p.name, tostring(p.rank), tostring(p.max))
    end
    if #profs > 0 then
        lines[#lines + 1] = "Professions: " .. table.concat(profs, ", ") .. "."
    end
    for _, p in ipairs(s.professions and s.professions.list or {}) do
        local read = s.recipes and s.recipes[tostring(p.skillLine)]
        if read then
            lines[#lines + 1] = string.format("%s recipes: %d known (%d in the data file), read %s.", p.name,
                #read.ids, read.inFile or 0, ago(read.at))
        elseif craftsIn(data, p.skillLine) then
            lines[#lines + 1] = string.format("%s recipes: open its window once so plans know them.", p.name)
        end
    end
    local cds = {}
    for _, c in ipairs(H.Cooldowns(s, data, Compat.Now())) do
        cds[#cds + 1] = cooldownText(c)
    end
    if #cds > 0 then
        lines[#lines + 1] = "Cooldowns: " .. table.concat(cds, "; ") .. "."
    end
    local seen = {}
    for _, t in pairs(ForeverAHPlannerDB.trainers or {}) do
        local n = 0
        for _ in pairs(t.recipes or {}) do
            n = n + 1
        end
        seen[#seen + 1] = string.format("%s %d recipes (%s)", tostring(t.name or "?"), n, ago(t.at or 0))
    end
    table.sort(seen)
    lines[#lines + 1] = #seen > 0 and ("Trainers recorded: " .. table.concat(seen, ", ") .. ".")
        or "Trainers recorded: none yet (open a profession trainer so plans can suggest its recipes)."
    local alts = {}
    local me = Compat.CharacterKey()
    for key, c in pairs(ForeverAHPlannerDB.chars) do
        if key ~= me and c.gold then
            alts[#alts + 1] = string.format("%s %s (%s)", charName(key), money(c.gold), ago(c.goldAt or 0))
        end
    end
    table.sort(alts)
    if #alts > 0 then
        lines[#lines + 1] = "Gold on your other characters: " .. table.concat(alts, ", ") .. "."
    end
    return lines
end

--- /fahp held [text]: trade goods, consumables and crafted gear you hold (bags, bank, mailbox), most
--- valuable first, with where they are; `text` filters by name.
local function printHeld(filter)
    local H, s = ns.Holdings, charState()
    local own = plannedHouses()
    local data = FAHP_Data
    local fields = data and data.itemFields and DataFile.FieldIndex(data) or {}
    local list, other = H.ForSale(H.Merge(s, ForeverAHPlannerDB.warband), fields, own, data)
    filter = filter ~= "" and string.lower(filter) or nil
    local shown = 0
    for _, f in ipairs(list) do
        local id = ns.Market.ItemId(f.key)
        local name = Compat.ItemName(id) or ("item " .. id)
        if not filter or string.find(string.lower(name), filter, 1, true) then
            shown = shown + 1
            if shown <= 25 then
                local where = {}
                for _, place in ipairs(H.PLACES) do
                    if f.e[place] then
                        where[#where + 1] = H.PLACE_NAMES[place] .. " " .. f.e[place]
                    end
                end
                Compat.Print(string.format("%d x %s: %s  |cff9d9d9d(%s%s)|r", f.units, ns.Style.ItemText(id, true),
                    f.value > 0 and ns.Style.MoneyShort(f.total) or "no market", table.concat(where, ", "),
                    f.e.b > 0 and (", " .. f.e.b .. " soulbound") or ""))
            end
        end
    end
    if shown > 25 then
        Compat.Print(string.format("... and %d more. /fahp held <name> narrows the list.", shown - 25))
    elseif shown == 0 then
        Compat.Print(filter and "No trade goods or consumables held match that." or
            "No trade goods or consumables held (bags read at login; bank and mailbox when you open them).")
    end
    if not filter and other > 0 then
        Compat.Print(string.format("|cff9d9d9d%s held that plans won't sell as they are (gear, recipes,"
            .. " quest items, soulbound).|r", plural(other, "other kind")))
    end
end

--- /fahp recipes: your known recipes (from the game, plus any a profession window listed that the
--- data file doesn't have), and their cooldowns.
local function printRecipes()
    ns.Detect.ReadFromGame()
    local H, s, data = ns.Holdings, charState(), FAHP_Data
    local any = false
    for _, read in pairs(s.recipes or {}) do
        any = true
        local names, missing = {}, 0
        for _, id in ipairs(read.ids) do
            if H.Recipe(data, id) then
                names[#names + 1] = recipeName(id)
            else
                missing = missing + 1
            end
        end
        table.sort(names)
        Compat.Print(string.format("%s (skill %s/%s, %d known, read %s): %s%s", tostring(read.name),
            tostring(read.rank), tostring(read.max), #read.ids, ago(read.at), table.concat(names, ", "),
            missing > 0 and string.format(". |cffffcc00%d not in the data file.|r", missing) or "."))
    end
    if not any then
        Compat.Print("No recipes read yet: open a profession window (Alchemy, say) once.")
        return
    end
    local cds = {}
    for _, c in ipairs(H.Cooldowns(s, data, Compat.Now())) do
        cds[#cds + 1] = cooldownText(c)
    end
    if #cds > 0 then
        Compat.Print("Cooldowns: " .. table.concat(cds, "; ") .. ".")
    end
end

--- Your professions that craft (have recipes in the data file), from the skill list.
local function craftingProfessions(state, data)
    local list = {}
    for _, p in ipairs(state.professions and state.professions.list or {}) do
        if craftsIn(data, tonumber(p.skillLine)) then
            list[#list + 1] = p
        end
    end
    return list
end

--- Show profession `skillLine` on the Leveling tab, planned to its maximum.
function ns.SelectLevelProfession(skillLine)
    local settings = ForeverAHPlannerDB.settings
    settings.levelSkillLine, settings.levelTarget = skillLine, 0
end

local lastKey, lastResult -- the last plans built, reused while nothing they depend on changed

--- Everything the planner needs from the game, then all four plans. Returns
--- { plans, env, own, footer } or { error = text }. Reuses the last plans while the data file,
--- house, gold and settings are unchanged (opening the window must not rebuild); `force`
--- (Replan) always rebuilds.
--- One line on where travel times come from, and the auction houses recorded so far.
function ns.TravelStatus()
    local ok, version = Compat.TravelAvailable()
    local names = {}
    for _, p in ipairs(ForeverAHPlannerDB.places and ForeverAHPlannerDB.places.ah or {}) do
        names[#names + 1] = string.format("%s (%s)", p.name or "?", p.faction or "?")
    end
    local recorded = #names > 0 and ("AHs recorded: " .. table.concat(names, ", ") .. ".")
        or "No AH recorded yet: open each auctioneer once."
    if ok then
        return string.format("Travel times: Shortest Path Forever%s. %s", version and (" " .. version) or "", recorded)
    end
    return string.format("Travel times: Shortest Path Forever isn't installed, so a Blackwater trip counts the"
        .. " settings tab's round trip. Get it at %s. %s", Compat.TRAVEL_URL, recorded)
end

-- Travel times (location-aware planning, Planner/Travel.lua) from Shortest Path Forever: from
-- where you stand to each AH you've recorded, measured each build, and between your faction's
-- AHs and the Blackwater ones, kept TRAVEL_KEEP seconds (they barely change). An estimate it
-- hasn't cached may take a few milliseconds, so a sliced build gives the frame back after each
-- (its author asks callers for at most one a frame).
local TRAVEL_KEEP = 600
local betweenKept = {} -- "map:x:y>map:x:y" -> { at, minutes }

local function breathe()
    local s = ns.slice
    if s and coroutine.running() == s.co then
        coroutine.yield()
    end
end

--- Minutes from place `from` (nil: where you stand) to `to`, by Shortest Path Forever, or nil
--- and why: between two places kept TRAVEL_KEEP seconds, from where you stand in `here` (one
--- build).
local function estimate(from, to, here)
    local key = string.format("%s:%.3f:%.3f>%s:%.3f:%.3f", tostring(from and from.map or "you"),
        from and from.x or 0, from and from.y or 0, tostring(to.map), to.x, to.y)
    local now = Compat.Now()
    local kept = from and betweenKept[key] or here[key]
    if kept and (not from or now - kept.at <= TRAVEL_KEEP) then
        return kept.minutes
    end
    local seconds, why = Compat.TravelSeconds(from, to)
    kept = { at = now, minutes = seconds and seconds / 60 or nil }
    if from and seconds then
        betweenKept[key] = kept
    elseif not from then
        here[key] = kept
    end
    breathe()
    return kept.minutes, why
end

--- env.travel (Planner/Travel.lua), or nil without Shortest Path Forever: from where you stand to
--- each AH you've recorded, and between your faction's AHs and the Blackwater ones. `retry` is
--- true when it was still loading: the plans are then built again next time. Its `estimate`
--- times trips to vendors, trainers and banks while steps are placed (Part B).
local function travelTable()
    if not Compat.TravelAvailable() then
        return nil, false
    end
    local places = ns.Travel.AuctionPlaces(ForeverAHPlannerDB.places, Compat.PlayerFaction())
    local hereKept = {}
    local t = { source = "spf", places = places, here = {}, between = {},
        estimate = function(from, to) return (estimate(from, to, hereKept)) end }
    local retry = false
    for _, p in ipairs(places) do
        local minutes, why = estimate(nil, p, hereKept)
        t.here[p.id] = minutes
        retry = retry or why == "loading"
    end
    for _, a in ipairs(places) do
        t.between[a.id] = {}
        for _, b in ipairs(places) do
            if a.side ~= b.side then
                local minutes, why = estimate(a, b, hereKept)
                t.between[a.id][b.id] = minutes
                retry = retry or why == "loading"
            end
        end
    end
    return t, retry
end

--- How many places of each kind are recorded: plans are rebuilt when one is added.
local function placesKey()
    local places, parts = ForeverAHPlannerDB.places or {}, {}
    for _, kind in ipairs({ "ah", "bank", "merchant", "trainer" }) do
        parts[#parts + 1] = #(places[kind] or {})
    end
    return table.concat(parts, ",")
end

--- Where you stand, coarsely (a twentieth of the map): plans are rebuilt when you've moved.
local function positionKey()
    local pos = Compat.PlayerPosition()
    if not pos then
        return "?"
    end
    return string.format("%s:%d:%d", tostring(pos.map), math.floor(pos.x * 20), math.floor(pos.y * 20))
end

-- Vendor prices as the game client has them (Compat.ItemSellPrice), kept for the session: they
-- don't change, and the data file's are wrong for some Forever items.
local sellPrices = {}
--- Your standing ({ [faction id] = 0 Hated .. 7 Exalted }) with each faction a recipe source in
--- the data file asks reputation of.
local function standingsFor(data)
    local out = {}
    for _, src in pairs(data.recipeSources or {}) do
        local id = src.rep and src.rep[1]
        if id and out[id] == nil then
            out[id] = Compat.FactionStanding(id) or false
        end
    end
    for id, v in pairs(out) do
        if v == false then
            out[id] = nil
        end
    end
    return out
end

local function clientSellPrice(itemId, load)
    local price = sellPrices[itemId]
    if price == nil then
        price = Compat.ItemSellPrice(itemId, load)
        if price then
            sellPrices[itemId] = price
        end
    end
    return price
end

function ns.BuildPlans(force)
    local own, neutral, check, err, ownAt, neutralAt = plannedHouses()
    if not check.ok then
        return { error = DataFile.ReasonText(check.reason) }
    elseif err == "ruleset-unknown" then
        return { error = "Pick your ruleset first: /fahp ruleset <name>" }
    elseif err == "house-missing" or not own then
        return { error = "Your auction house is not in the data file. /fahp status shows why." }
    end
    local data = FAHP_Data
    local settings = ForeverAHPlannerDB.settings
    -- Professions, known recipes and their cooldowns, from the game now: no profession window
    -- needed, and what changed while the addon was off counts.
    ns.Detect.ReadFromGame()
    -- Buys you skipped stay out of new plans until a data file built after you skipped them
    -- loads, or a scan of that house: the data that planned them showed listings that were
    -- gone when you looked. Keys are "item@own" / "item@neutral".
    local skipped, skip, skipKeys = charState().skipped or {}, {}, {}
    local freshAt = { own = math.max(data.generatedAt or 0, ownAt or 0),
        neutral = math.max(data.generatedAt or 0, neutralAt or 0) }
    for k, at in pairs(skipped) do
        if at >= (freshAt[string.match(k, "@(%a+)$")] or data.generatedAt or 0) then
            skip[k] = true
            skipKeys[#skipKeys + 1] = k
        else
            skipped[k] = nil
        end
    end
    table.sort(skipKeys)
    -- What you hold and can craft (2c). Units the followed plan already sells (its post and
    -- vendor steps whose items it bought or crafted: Run.Carries) are reserved, so new plans
    -- don't sell them twice; Replan keeps those steps.
    local state = charState()
    local reserve, reserveKeys = {}, {}
    local run = state.run
    for _, s in ipairs(run and run.steps or {}) do
        if s.key and ns.Run.Carries(run, s) then
            reserve[s.key] = (reserve[s.key] or 0) + math.max(0, ns.Run.Sellable(run, s) - s.done)
        end
    end
    for k, n in pairs(reserve) do
        reserveKeys[#reserveKeys + 1] = k .. "=" .. n
    end
    table.sort(reserveKeys)
    local now = Compat.Now()
    -- Recipes on cooldown: plans may cast them once ready, within their window (2d).
    local readyAt, readyKeys = {}, {}
    for _, c in ipairs(ns.Holdings.Cooldowns(state, data, now)) do
        if c.left and c.left > 0 then
            readyAt[c.spellId] = c.readyAt
            readyKeys[#readyKeys + 1] = c.spellId .. "@" .. c.readyAt
        end
    end
    local key = table.concat({ tostring(data.generatedAt), tostring(own.id), tostring(neutral and neutral.id),
        tostring(ownAt), tostring(neutralAt),
        table.concat(skipKeys, ","), tostring(ns.Detect.version), table.concat(reserveKeys, ","),
        table.concat(readyKeys, ","),
        Compat.PlayerMoney(), tostring(Compat.PlayerLevel()), settings.goldTargetCopper, settings.windowDays,
        tostring(settings.riskQuickest), tostring(settings.riskMost),
        settings.timeBudgetMinutes, settings.travelMinutes, settings.paybackDays, settings.levelSkillLine,
        settings.levelTarget, settings.maxCapitalCopper, settings.minProfitCopper, tostring(settings.blackwater),
        tostring(settings.stations), tostring(settings.useBank), tostring(settings.useBags),
        tostring(Compat.TravelAvailable()), placesKey(), positionKey() }, "|")
    if not force and key == lastKey and lastResult then
        return lastResult
    end
    local travel, travelRetry = travelTable()
    local env = {
        data = data,
        own = own,
        -- Off on the settings tab: your faction's AH only (no trip, no arbitrage).
        neutral = settings.blackwater ~= false and neutral or nil,
        gold = Compat.PlayerMoney(),
        goldTarget = settings.goldTargetCopper,
        windowDays = settings.windowDays,
        riskCap = { quickest = settings.riskQuickest or "high", most = settings.riskMost or "high" },
        sessionMinutes = settings.timeBudgetMinutes,
        castSeconds = Compat.CastSeconds,
        travelMinutes = settings.travelMinutes,
        travel = travel,
        places = ForeverAHPlannerDB.places,
        historyDays = data.historyDays or 0,
        learningDays = DataFile.LEARNING_DAYS,
        learning = check.learning,
        stale = check.stale,
        skip = skip,
        held = ns.Holdings.Merge(state, ForeverAHPlannerDB.warband, {
            bags = settings.useBags ~= false, mail = settings.useBags ~= false,
            bank = settings.useBank ~= false, warband = settings.useBank ~= false }),
        -- Tools a recipe needs (Runed Silver Rod, Blacksmith Hammer): in your bags or bank,
        -- whatever the bags and bank switches say (Holdings.Tools).
        tools = ns.Holdings.Tools(state, ForeverAHPlannerDB.warband),
        reserve = reserve,
        known = ns.Holdings.Known(state),
        readyAt = readyAt,
        now = now,
        professions = ns.Holdings.ProfessionRanks(state),
        professionMax = select(2, ns.Holdings.ProfessionRanks(state)),
        trainers = ns.Holdings.TrainerRecipes(ForeverAHPlannerDB.trainers),
        rankCosts = ns.Holdings.RankCosts(ForeverAHPlannerDB.trainers),
        playerLevel = Compat.PlayerLevel(),
        faction = Compat.PlayerFaction(),
        professionList = craftingProfessions(state, data),
        levelSkillLine = settings.levelSkillLine,
        levelTarget = settings.levelTarget,
        paybackDays = settings.paybackDays,
        capitalCap = settings.maxCapitalCopper,
        minProfit = settings.minProfitCopper,
        stations = settings.stations ~= false,
        vendorPrice = clientSellPrice,
        -- Recipe sources (data file minor 4): merchants you recorded (their recipe items), and
        -- your standing with the factions recipe items ask reputation of.
        merchants = ForeverAHPlannerDB.places and ForeverAHPlannerDB.places.merchant or {},
        standings = standingsFor(data),
        -- Where a zone is (its middle), for trips to NPCs the recipe sources name by zone only.
        zonePlace = function(zone)
            local map = Compat.ZoneMapId(zone)
            return map and { map = map, x = 0.5, y = 0.5, name = zone } or nil
        end,
    }
    local parts = { string.format("Data %s old, %d day%s of history", DataFile.FormatAge(check.age),
        env.historyDays, env.historyDays == 1 and "" or "s") }
    if ownAt then
        parts[#parts + 1] = "AH scanned " .. DataFile.FormatAge(now - ownAt) .. " ago"
    end
    if neutralAt then
        parts[#parts + 1] = "Blackwater scanned " .. DataFile.FormatAge(now - neutralAt) .. " ago"
    end
    parts[#parts + 1] = "gold " .. DataFile.FormatMoneyShort(env.gold)
    local footer = table.concat(parts, "  |  ")
    -- Shortest Path Forever still loading: build again next time rather than keep these.
    lastKey = not travelRetry and key or nil
    lastResult = { plans = ns.Plans.BuildAll(env), env = env, own = own, footer = footer }
    return lastResult
end

-- Building plans a slice at a time (6 Dec 2026: a Replan froze the game about 0.5 s). WoW runs
-- addon code on its main thread, so ns.BuildPlans runs in a coroutine that gives the frame back
-- whenever it has used SLICE_MS of it (Market.Pause, called in the planner's long loops), and
-- carries on next frame. The plans are the same as a direct call's; they just arrive a few
-- frames later.
ns.SLICE_MS = 8
local building -- the build in progress: { co, force, callbacks }

--- Whether a sliced build is running (the plan window shows "Planning..." meanwhile).
function ns.PlansBuilding()
    return building ~= nil
end

--- ns.BuildPlans(force) without freezing the game: `done(result, slices)` gets its result (and
--- how many frames it took), at once when
--- it takes under a slice (reused plans), else a few frames later. A request made while a build
--- runs waits for it, and a Replan (`force`) asked of a build that wasn't one runs after it.
function ns.BuildPlansSliced(force, done)
    if building then
        if force and not building.force then
            building.again = true
        end
        building.callbacks[#building.callbacks + 1] = done
        return
    end
    local job = { force = force, callbacks = { done }, slices = 0 }
    building = job
    job.co = coroutine.create(function()
        return ns.BuildPlans(force)
    end)
    local function step()
        job.slices = job.slices + 1
        local started = Compat.Clock()
        ns.slice = { co = job.co, over = function() return Compat.Clock() - started >= ns.SLICE_MS end }
        local ok, result = coroutine.resume(job.co)
        ns.slice = nil
        if coroutine.status(job.co) ~= "dead" then
            Compat.After(0, step) -- the next frame
            return
        end
        if not ok then
            result = { error = "Planning failed: " .. tostring(result) }
        end
        building = nil
        if job.again then
            -- A Replan came in during a plain build: rebuild, then answer everyone.
            ns.BuildPlansSliced(true, function(r, more)
                for _, cb in ipairs(job.callbacks) do
                    cb(r, job.slices + more)
                end
            end)
            return
        end
        for _, cb in ipairs(job.callbacks) do
            cb(result, job.slices)
        end
    end
    step()
end

--- Plans as chat lines, for when the window can't open.
local function printPlans()
    local result = ns.BuildPlans()
    if not result.plans then
        Compat.Print(result.error)
        return
    end
    local money = DataFile.FormatMoneyShort
    for _, kind in ipairs(ns.Plans.ORDER) do
        local p = result.plans[kind]
        Compat.Print(string.format("%s: profit %s, capital %s, %d actions. %s", p.title, money(p.profit), money(p.capital),
            #p.actions, p.mainRisk))
    end
    local lines = ns.PlanWindow.StepLines(result.plans.most, result.env.travelMinutes)
    for i = 1, math.min(#lines, 8) do
        Compat.Print("  " .. lines[i])
    end
end

local function openPlans(arg)
    if arg == "chat" then
        printPlans()
        return
    end
    local ok, err = ns.PlanWindow.Toggle()
    if not ok then
        Compat.Print("The plan window failed to open (" .. tostring(err) .. "). Plans in chat instead:")
        printPlans()
    end
end

--- /fahp set [target|window|session|...] <number>: the plans' inputs; /fahp set risk: their caps.
local SETTINGS = {
    target = { key = "goldTargetCopper", scale = 10000, min = 1, max = 1000000, unit = "gold",
        help = "profit the quickest-gold plan aims to make, on top of the gold you have" },
    window = { key = "windowDays", scale = 1, min = 1, max = 14, unit = "days", help = "most-gold plan's deadline" },
    session = { key = "timeBudgetMinutes", scale = 1, min = 5, max = 600, unit = "min",
        help = "one play session a day: how many casts of a short cooldown fit in it, and the deadline plan's play time" },
    travel = { key = "travelMinutes", scale = 1, min = 0, max = 120, unit = "min",
        help = "round trip to your nearest Blackwater AH (Booty Bay, Gadgetzan, Everlook)" },
    payback = { key = "paybackDays", scale = 1, min = 1, max = 60, unit = "days",
        help = "Investments: the longest payback period to suggest" },
    levelto = { key = "levelTarget", scale = 1, min = 0, max = 450, unit = "skill",
        help = "Leveling: the skill to plan to for the profession picked (0 = its maximum)" },
    capital = { key = "maxCapitalCopper", scale = 10000, min = 0, max = 1000000, unit = "gold",
        help = "the most gold Quickest and Deadline may tie up in buys and deposits (0 = all you have)" },
    minprofit = { key = "minProfitCopper", scale = 100, min = 0, max = 10000, unit = "silver",
        help = "the least profit after risk a step must make to be planned" },
}
local SETTING_ORDER = { "target", "window", "session", "travel", "payback", "capital", "minprofit" }

-- On / off settings (the settings tab's check boxes; /fahp set <name> on|off).
local TOGGLES = {
    blackwater = { key = "blackwater",
        help = "travel to a Blackwater AH (off: plans buy and sell on your faction's AH only)" },
    stations = { key = "stations", help = "craft recipes that need a workstation other than an anvil, forge or"
        .. " cooking fire (Tanning Rack, Spinning Wheel, Fermenter, ...)" },
    bank = { key = "useBank", help = "sell and craft with what's in your bank" },
    bags = { key = "useBags", help = "sell and craft with what's in your bags and mailbox" },
}
local TOGGLE_ORDER = { "blackwater", "stations", "bank", "bags" }
local ON_WORDS = { on = true, yes = true, ["true"] = true, ["1"] = true }
local OFF_WORDS = { off = true, no = true, ["false"] = true, ["0"] = true }

--- An on / off setting (TOGGLES) and its definition { key, help }.
function ns.GetToggle(name)
    local def = TOGGLES[name]
    return ForeverAHPlannerDB.settings[def.key] ~= false, def
end

--- Turn an on / off setting on or off. Returns ok and a message.
function ns.SetToggle(name, on)
    local def = TOGGLES[name]
    if not def then
        return false, "Unknown setting " .. tostring(name) .. "."
    end
    ForeverAHPlannerDB.settings[def.key] = on and true or false
    return true, string.format("%s %s.", name, on and "on" or "off")
end

-- Display settings (the Settings tab's Display rows; /fahp set quiet|planopacity|stepopacity|nextsteps).
-- Kept with the other UI state in ForeverAHPlannerDB.ui, account-wide; they aren't plan inputs,
-- so changing one doesn't rebuild the plans. Opacity is the windows' background, in percent. The
-- step panel's starts at 0, like the quest tracker's, under a key of its own: until 22 Dec 2026 it
-- was a window, and an opacity saved for that (stepOpacity) would put a box behind the text.
local OPACITY = { planopacity = { key = "planOpacity", window = "plan window", default = 100 },
    stepopacity = { key = "stepBackdrop", window = "step panel", default = 0 } }
local OPACITY_ORDER = { "planopacity", "stepopacity" }
ns.OPACITY_MIN = 0

local function uiState()
    ForeverAHPlannerDB.ui = ForeverAHPlannerDB.ui or {}
    return ForeverAHPlannerDB.ui
end

--- Whether the addon's own chat messages are hidden (ns.Notice).
function ns.QuietChat()
    return type(ForeverAHPlannerDB) == "table" and type(ForeverAHPlannerDB.ui) == "table"
        and ForeverAHPlannerDB.ui.quietChat == true
end

--- Whether every chat message from the addon is hidden (Compat.Print), replies and errors too.
function ns.SilentChat()
    return type(ForeverAHPlannerDB) == "table" and type(ForeverAHPlannerDB.ui) == "table"
        and ForeverAHPlannerDB.ui.silentChat == true
end

--- Hide (true) or show every chat message from the addon. Returns ok and a message.
function ns.SetSilentChat(on)
    uiState().silentChat = on and true or nil
    return true, on and "All chat messages hidden (/fahp set silent off shows them again)."
        or "Chat messages shown" .. (ns.QuietChat() and " (only replies, errors and cooldown reminders: /fahp set"
            .. " quiet off for the rest)." or ".")
end

--- Hide (true) or show the addon's own chat messages. Returns ok and a message.
function ns.SetQuietChat(on)
    uiState().quietChat = on and true or nil
    return true, on and "Chat messages hidden: only replies to /fahp commands, errors and cooldown reminders show."
        or "Chat messages shown."
end

--- Background opacity of `name` (planopacity | stepopacity), in percent.
function ns.GetOpacity(name)
    local def = OPACITY[name]
    local saved = type(ForeverAHPlannerDB) == "table" and type(ForeverAHPlannerDB.ui) == "table"
        and ForeverAHPlannerDB.ui[def.key]
    return type(saved) == "number" and saved or def.default
end

--- Set `name`'s background opacity (0 to 100 percent) and apply it. Returns ok and a message.
function ns.SetOpacity(name, percent)
    local def = OPACITY[name]
    if not def or type(percent) ~= "number" then
        return false, "Enter a number."
    elseif percent < ns.OPACITY_MIN or percent > 100 then
        return false, string.format("%s must be between %d and 100 percent.", name, ns.OPACITY_MIN)
    end
    percent = math.floor(percent + 0.5)
    uiState()[def.key] = percent ~= def.default and percent or nil
    ns.PlanWindow.ApplyOpacity()
    ns.StepPanel.ApplyOpacity()
    return true, string.format("The %s's background is now %d%% opaque.", def.window, percent)
end

-- What the step panel does on its own (22 Dec 2026, the user), each on unless turned off; /fahp set
-- <name> on|off.
local STEP_OPTIONS = {
    snapah = { key = "stepSnapAH", on = "snaps to the auction house window", off = "stays put at the auction house" },
    snapbank = { key = "stepSnapBank", on = "snaps to the bank window", off = "stays put at the bank" },
    hidecombat = { key = "stepHideCombat", on = "hides while you're in combat", off = "stays in combat" },
    hideinstance = { key = "stepHideInstance", on = "hides in dungeons, raids and battlegrounds",
        off = "stays in dungeons, raids and battlegrounds" },
}
local STEP_OPTION_ORDER = { "snapah", "snapbank", "hidecombat", "hideinstance" }

function ns.GetStepOption(name)
    return uiState()[STEP_OPTIONS[name].key] ~= false
end

--- Turn a step panel option on or off. Returns ok and a message.
function ns.SetStepOption(name, on)
    local def = STEP_OPTIONS[name]
    if on then
        uiState()[def.key] = nil -- the default
    else
        uiState()[def.key] = false
    end
    ns.StepPanel.ApplyOptions()
    return true, "The step panel " .. (on and def.on or def.off) .. "."
end

ns.NEXT_STEPS_MAX = 10
local NEXT_STEPS_DEFAULT = 5

--- How many steps the step panel lists under the current one.
function ns.GetNextSteps()
    local saved = type(ForeverAHPlannerDB) == "table" and type(ForeverAHPlannerDB.ui) == "table"
        and ForeverAHPlannerDB.ui.nextSteps
    return type(saved) == "number" and saved or NEXT_STEPS_DEFAULT
end

--- Set how many next steps the step panel lists (0 to NEXT_STEPS_MAX). Returns ok and a message.
function ns.SetNextSteps(n)
    if type(n) ~= "number" or n < 0 or n > ns.NEXT_STEPS_MAX then
        return false, string.format("nextsteps must be between 0 and %d.", ns.NEXT_STEPS_MAX)
    end
    n = math.floor(n + 0.5)
    uiState().nextSteps = n ~= NEXT_STEPS_DEFAULT and n or nil
    ns.StepPanel.Render()
    return true, string.format("The step panel lists %d step%s after the current one.", n, n == 1 and "" or "s")
end

-- True while a /fahp command runs: its replies show even with chat messages hidden.
local replying = false

--- A chat message the addon says on its own (at login, as steps finish, ...), hidden with the
--- Settings tab's "Hide chat messages" unless a /fahp command asked for it, and with "Hide all
--- chat messages" (ns.SilentChat) always. Replies to a click
--- that did nothing, errors, and cooldown reminders use Compat.Print and always show. Returns
--- whether it was shown.
function ns.Notice(msg)
    if ns.SilentChat() and not ns.debug then
        return false
    elseif replying or not ns.QuietChat() then
        Compat.Print(msg)
        return true
    end
    return false
end

-- The plans with a risk cap: their setting and the name used in /fahp set risk.
local RISK_SETTINGS = { quickest = "riskQuickest", most = "riskMost" }
local RISK_NAMES = { quickest = "quickest", deadline = "most", most = "most" }

--- A plan's highest risk per step ("low" | "medium" | "high"; Plans.WithinRisk).
function ns.GetRiskCap(kind)
    return ForeverAHPlannerDB.settings[RISK_SETTINGS[kind]] or "high"
end

--- Set plan `kind`'s (quickest / most) highest risk. Returns ok and a message.
function ns.SetRiskCap(kind, level)
    local key = RISK_SETTINGS[kind]
    local valid = false
    for _, l in ipairs(ns.Plans.RISK_LEVELS) do
        valid = valid or l == level
    end
    if not (key and valid) then
        return false, "Use /fahp set risk <quickest|deadline> <low|medium|high>."
    end
    ForeverAHPlannerDB.settings[key] = level
    return true, string.format("%s: max risk %s.", ns.Plans.TITLES[kind], level)
end

--- /fahp set risk <quickest|deadline> <low|medium|high>
local function setRisk(arg)
    local plan, level = string.match(string.lower(arg or ""), "^(%a*)%s*(%a*)$")
    local kind = RISK_NAMES[plan or ""]
    local ok, message = ns.SetRiskCap(kind or "", level or "")
    if not ok then
        message = message .. string.format(" Now: quickest %s, deadline %s.", ns.GetRiskCap("quickest"),
            ns.GetRiskCap("most"))
    end
    Compat.Print(message)
end

local function setOption(arg)
    local settings = ForeverAHPlannerDB.settings
    local riskArg = string.match(string.lower(arg or ""), "^risk%s*(.*)$")
    if riskArg then
        setRisk(riskArg)
        return
    end
    local name, value = string.match(arg or "", "^(%a*)%s*(%S*)$")
    name, value = string.lower(name or ""), string.lower(value or "")
    if TOGGLES[name] and (ON_WORDS[value] or OFF_WORDS[value]) then
        local _, message = ns.SetToggle(name, ON_WORDS[value] == true)
        Compat.Print(message)
        return
    elseif STEP_OPTIONS[name] and (ON_WORDS[value] or OFF_WORDS[value]) then
        local _, message = ns.SetStepOption(name, ON_WORDS[value] == true)
        Compat.Print(message)
        return
    elseif (name == "quiet" or name == "silent") and (ON_WORDS[value] or OFF_WORDS[value]) then
        local set = name == "quiet" and ns.SetQuietChat or ns.SetSilentChat
        local _, message = set(ON_WORDS[value] == true)
        Compat.Print(message, true) -- shown even when it turns all chat off
        return
    end
    local def = SETTINGS[name]
    local n = tonumber(value)
    if OPACITY[name] and n then
        local _, message = ns.SetOpacity(name, n)
        Compat.Print(message)
        return
    elseif name == "nextsteps" and n then
        local _, message = ns.SetNextSteps(n)
        Compat.Print(message)
        return
    end
    if not def or not n then
        for _, k in ipairs(SETTING_ORDER) do
            local d = SETTINGS[k]
            Compat.Print(string.format("/fahp set %s <%s>: %s (now %s)", k, d.unit, d.help, settings[d.key] / d.scale))
        end
        for _, k in ipairs(TOGGLE_ORDER) do
            Compat.Print(string.format("/fahp set %s <on|off>: %s (now %s)", k, TOGGLES[k].help,
                ns.GetToggle(k) and "on" or "off"))
        end
        Compat.Print(string.format("/fahp set risk <quickest|deadline> <low|medium|high>: the highest risk a step may"
            .. " have (now quickest %s, deadline %s)", ns.GetRiskCap("quickest"), ns.GetRiskCap("most")))
        Compat.Print(string.format("/fahp set quiet <on|off>: hide the addon's own chat messages (now %s)",
            ns.QuietChat() and "on" or "off"))
        Compat.Print(string.format("/fahp set silent <on|off>: hide every chat message from the addon, replies and"
            .. " errors too (now %s)", ns.SilentChat() and "on" or "off"))
        for _, k in ipairs(OPACITY_ORDER) do
            Compat.Print(string.format("/fahp set %s <%d-100>: the %s's background opacity in percent (now %d)", k,
                ns.OPACITY_MIN, OPACITY[k].window, ns.GetOpacity(k)))
        end
        for _, k in ipairs(STEP_OPTION_ORDER) do
            Compat.Print(string.format("/fahp set %s <on|off>: the step panel %s (now %s)", k, STEP_OPTIONS[k].on,
                ns.GetStepOption(k) and "on" or "off"))
        end
        Compat.Print(string.format("/fahp set nextsteps <0-%d>: steps the step panel lists after the current one"
            .. " (now %d)", ns.NEXT_STEPS_MAX, ns.GetNextSteps()))
        return
    end
    local _, message = ns.SetSetting(name, n)
    Compat.Print(message)
end

--- A plan input in its unit (gold, days, minutes) and its definition { unit, min, max, help }.
function ns.GetSetting(name)
    local def = SETTINGS[name]
    return ForeverAHPlannerDB.settings[def.key] / def.scale, def
end

--- The profession the Leveling tab shows (the one the last plans picked: settings.levelSkillLine
--- is account-wide, so it may name one this character doesn't have) and its name, skill now and
--- skill line; nil when none is known.
local function levelingProfession()
    local plan = lastResult and lastResult.plans and lastResult.plans.level
    local sl = plan and plan.skillLine or ForeverAHPlannerDB.settings.levelSkillLine
    if (sl or 0) == 0 then
        return nil
    end
    local state = charState()
    local rank = ns.Holdings.ProfessionRanks(state)[sl]
    local name = "the profession"
    for _, p in ipairs(state.professions and state.professions.list or {}) do
        if tonumber(p.skillLine) == sl then
            name = p.name
        end
    end
    return name, rank, sl
end

--- Set a plan input (target, window, session, travel, ...) in its unit. Returns ok and a
--- message to show.
function ns.SetSetting(name, n)
    local def = SETTINGS[name]
    if not def or type(n) ~= "number" then
        return false, "Enter a number."
    elseif n < def.min or n > def.max then
        return false, string.format("%s must be between %s and %s %s.", name, def.min, def.max, def.unit)
    end
    local note = ""
    if name == "levelto" then
        local prof, rank, sl = levelingProfession()
        if n ~= 0 and rank and n <= rank then
            -- At or below the skill you have: the next point up (0 still means its maximum).
            n, note = math.min(rank + 1, def.max), string.format(" (%s is at %d already)", prof, rank)
        end
        -- The target is for the profession shown: the plans apply it to that one only.
        ForeverAHPlannerDB.settings.levelSkillLine = sl or ForeverAHPlannerDB.settings.levelSkillLine
    end
    ForeverAHPlannerDB.settings[def.key] = math.floor(n * def.scale + 0.5)
    return true, string.format("%s set to %s %s%s.", name, n, def.unit, note)
end

--- /fahp skillups [reset]: the skill-up formula's predicted chance against what your crafting
--- gave; reset clears the log.
local function printSkillUps(arg)
    if arg == "reset" then
        ForeverAHPlannerDB.skillups = {}
        Compat.Print("Skill-up log cleared.")
        return
    end
    local log = ForeverAHPlannerDB.skillups or {}
    local any = false
    for b = 0, 10 do
        local e = log[b]
        if e and e.casts > 0 then
            any = true
            Compat.Print(string.format("Predicted %s: %d crafts, %d skill-ups (%d%%; formula %d%%)",
                b == 10 and "100%" or string.format("%d-%d%%", b * 10, b * 10 + 9), e.casts, e.ups,
                math.floor(100 * e.ups / e.casts + 0.5), math.floor(100 * e.predicted / e.casts + 0.5)))
        end
    end
    if not any then
        Compat.Print("No crafts logged yet: each craft is logged when you make the next one in that profession.")
    end
end

--- /fahp level <profession> [target] [follow]: the cheapest way to level a profession with the
--- recipes you know and those a trainer or the AH teaches on the way (Planner/Leveling.lua), up to
--- your current maximum; "follow" follows it as a plan.
local function levelCommand(arg)
    local words = {}
    for w in string.gmatch(arg or "", "%S+") do
        words[#words + 1] = string.lower(w)
    end
    local follow = words[#words] == "follow"
    if follow then
        table.remove(words)
    end
    local target = tonumber(words[#words])
    if target then
        table.remove(words)
    end
    local name = table.concat(words, " ")
    local state = charState()
    local prof
    for _, p in ipairs(state.professions and state.professions.list or {}) do
        if name ~= "" and string.find(string.lower(p.name), name, 1, true) == 1 then
            prof = p
        end
    end
    if not prof then
        Compat.Print("Usage: /fahp level <profession> [target skill] [follow], e.g. /fahp level cooking 225")
        return
    end
    local result = ns.BuildPlans()
    if not result.env then
        Compat.Print(result.error)
        return
    end
    local env, sl = result.env, tonumber(prof.skillLine)
    if not env.professions[sl] then
        Compat.Print(string.format("Open your %s window once first, so the addon knows your recipes.", prof.name))
        return
    end
    local rank, max = env.professions[sl], env.professionMax[sl] or prof.max
    local ctx = ns.Candidates.Context(env.data, env.own, env.neutral, ns.Plans.INVEST_DAYS, env)
    local reach, why = ns.Leveling.Reach(ctx, sl)
    reach = reach or max
    target = target or ns.Plans.DefaultLevelTarget(rank, max, reach)
    if target > reach then
        Compat.Print(string.format("%s stops at %d (%s); planning to %d.", prof.name, reach,
            why or "no next rank known", reach))
        target = reach
    end
    if target <= rank then
        Compat.Print(string.format("%s is already at %d%s.", prof.name, rank,
            rank >= reach and why and (" (" .. why .. ")") or ""))
        return
    end
    local path, stuck = ns.Leveling.Path(ctx, sl, rank, target)
    if not path then
        Compat.Print(string.format("No recipe you know or have seen can give %s points at %d, or your AH lists too"
            .. " few of their reagents. Visit its trainer (with 'Unavailable' ticked) so the addon knows what it"
            .. " teaches.", prof.name, stuck))
        return
    end
    local money = DataFile.FormatMoneyShort
    Compat.Print(string.format("%s %d to %d: about %d casts, %s %s (reagents %s up front; what you craft counted at"
        .. " half its value).", prof.name, rank, path.to, path.casts, path.cost >= 0 and "costs" or "makes",
        money(math.abs(path.cost)), money(path.spend)))
    for _, sg in ipairs(path.segments) do
        Compat.Print(string.format("  %d-%d: %s, about %d casts", sg.from, sg.to, ns.Style.RecipeName(sg.spellId, sg.itemId),
            sg.casts))
    end
    for _, l in ipairs(path.learn) do
        Compat.Print(string.format("  learn %s at %d (%s, %s)", ns.Style.RecipeName(l.spellId, l.itemId), l.at,
            l.trainer and "trainer" or "AH", money(l.price)))
    end
    for _, t in ipairs(path.tools or {}) do
        Compat.Print(string.format("  at %d: %s %s (a tool for %s, %s)", t.at, t.how == "craft" and "craft" or "buy",
            ns.Style.ItemText(t.itemId), ns.Style.RecipeName(t.forSpell), t.how == "vendor" and "from a vendor"
            or t.how == "ah" and "on the AH" or "its reagents bought"))
    end
    for _, c in ipairs(path.crafts or {}) do
        Compat.Print(string.format("  at %d: craft %d x %s (a reagent for %s; its reagents bought)", c.at,
            math.floor(c.casts * c.makes), ns.Style.ItemText(c.itemId), ns.Style.RecipeName(c.forSpell)))
    end
    for _, r in ipairs(path.ranks or {}) do
        Compat.Print(string.format("  at %d: %s, %s", r.at, ns.Ranks.HowText(r, prof.name, r.itemId
            and Compat.ItemName(r.itemId)), r.known and money(r.price) or "cost not seen yet"))
    end
    -- The Leveling tab shows the same path (with Follow); Replan there rebuilds it.
    ns.SelectLevelProfession(sl)
    ForeverAHPlannerDB.settings.levelTarget = path.to
    if follow then
        ns.StepPanel.Start(ns.Plans.LevelPlan(path, string.format("Level %s to %d", prof.name, path.to), env.held))
    else
        ns.PlanWindow.Open("level")
    end
end

local RULESETS = { "pvp", "normal", "hardcore", "rp", "rp-pvp" }

--- /fahp ruleset <name> overrides detection for this character; /fahp ruleset auto clears it.
local function setRuleset(arg)
    if arg == "auto" or arg == "" then
        charState().rulesetOverride = nil
        local detected = DataFile.RulesetFromRules(Compat.RulesetFlags())
        Compat.Print("Ruleset override cleared. Detected: " .. (detected or "unavailable"))
        return
    end
    for _, r in ipairs(RULESETS) do
        if r == arg then
            charState().rulesetOverride = r
            Compat.Print("Ruleset set to " .. r .. " for this character (overrides detection).")
            return
        end
    end
    Compat.Print("Unknown ruleset. Choose one of: " .. table.concat(RULESETS, ", ") .. ", or auto")
end

local SOURCE_MAX = 3 -- recipes described in full by /fahp source; more are only named

--- /fahp source <recipe>: where recipes whose name contains `query` are learned (the data file's
--- recipe sources: trainers, vendors, quests, drops), for your faction.
local function printSource(query)
    local data = FAHP_Data
    if query == "" then
        Compat.Print("Usage: /fahp source <recipe name>, e.g. /fahp source arcanite")
        return
    elseif not (data and data.recipeSources) then
        Compat.Print("This data file has no recipe sources yet (it needs a newer collector; sync again later).")
        return
    end
    local q = string.lower(query)
    local matches = {}
    for key, src in pairs(data.recipeSources) do
        local spellId = tonumber(key)
        local name = spellId and Compat.SpellName(spellId)
        if name and string.find(string.lower(name), q, 1, true) then
            matches[#matches + 1] = { spellId = spellId, name = name, src = src }
        end
    end
    table.sort(matches, function(a, b) return a.name < b.name end)
    if #matches == 0 then
        Compat.Print("No recipe's name contains \"" .. query .. "\".")
        return
    end
    local known = ns.Holdings.Known(charState())
    local side = ns.Sources.SIDES[Compat.PlayerFaction() or ""]
    for i = 1, math.min(#matches, SOURCE_MAX) do
        local m = matches[i]
        Compat.Print(ns.Style.RecipeName(m.spellId, m.src.item) .. (known[m.spellId] and " (you know it)" or "") .. ":")
        for _, line in ipairs(ns.Sources.Describe(m.src, side, DataFile.FormatMoneyShort)) do
            Compat.Print("  " .. line)
        end
    end
    if #matches > SOURCE_MAX then
        local names = {}
        for i = SOURCE_MAX + 1, math.min(#matches, SOURCE_MAX + 10) do
            names[#names + 1] = matches[i].name
        end
        Compat.Print(string.format("%d more: %s%s. Type more of the name to see one.", #matches - SOURCE_MAX,
            table.concat(names, ", "), #matches > SOURCE_MAX + 10 and ", ..." or ""))
    end
end

local function dispatchSlash(msg)
    local cmd, arg = string.match(msg or "", "^%s*(%S*)%s*(.-)%s*$")
    cmd = string.lower(cmd or "")
    if cmd == "" or cmd == "status" then
        printStatus()
        for _, line in ipairs(holdingsLines((plannedHouses()))) do
            Compat.Print(line)
        end
    elseif cmd == "held" then
        printHeld(string.lower(arg))
    elseif cmd == "recipes" then
        printRecipes()
    elseif cmd == "source" then
        printSource(arg)
    elseif cmd == "level" then
        levelCommand(arg)
    elseif cmd == "skillups" then
        printSkillUps(string.lower(arg))
    elseif cmd == "plans" then
        openPlans(string.lower(arg))
    elseif cmd == "set" then
        setOption(arg)
    elseif cmd == "ruleset" then
        setRuleset(string.lower(arg))
    elseif cmd == "scan" then
        ns.Scanner.Start()
    elseif cmd == "step" then
        ns.StepPanel.Toggle()
    elseif cmd == "stop" then
        ns.StepPanel.Stop()
    elseif cmd == "coins" then
        local ui = ForeverAHPlannerDB.ui or {}
        ForeverAHPlannerDB.ui = ui
        ui.coinLetters = not ui.coinLetters or nil
        Compat.Print("Amounts now show coin " .. (ui.coinLetters and "letters (g s c)." or "icons."))
        ns.PlanWindow.Render()
        ns.StepPanel.Render()
    elseif cmd == "minimap" then
        ns.MinimapButton.Toggle()
    elseif cmd == "debug" then
        ns.debug = not ns.debug
        ForeverAHPlannerDB.debug = ns.debug or nil -- kept across logins, for what runs at login
        Compat.Print("Debug output " .. (ns.debug and "on" or "off") .. ".")
        local unknown = {}
        for _, list in ipairs({ ns.StepPanel.unregistered, ns.Detect.unregistered }) do
            for _, e in ipairs(list) do
                unknown[#unknown + 1] = e
            end
        end
        if ns.debug and #unknown > 0 then
            Compat.Print("Events this client doesn't know: " .. table.concat(unknown, ", "))
        end
    elseif cmd == "reset" then
        ForeverAHPlannerDB = defaults()
        Compat.Print("Saved settings reset.")
    else
        Compat.Print("Commands: /fahp status | /fahp plans [chat] | /fahp held [name] | /fahp recipes | /fahp source <recipe>"
            .. " | /fahp level <profession> [skill] [follow] | /fahp skillups | /fahp scan"
            .. " | /fahp step | /fahp stop | /fahp set"
            .. " | /fahp minimap | /fahp coins | /fahp ruleset <name|auto> | /fahp debug | /fahp reset")
    end
end

--- A /fahp command: what it says shows even with chat messages hidden (ns.Notice).
local function handleSlash(msg)
    replying = true
    local ok, err = pcall(dispatchSlash, msg)
    replying = false
    if not ok then
        error(err, 0)
    end
end

--- Login work: on PLAYER_LOGIN, or at ADDON_LOADED when the addon is loaded once you're already
--- in the world (PLAYER_LOGIN has fired by then, so it never comes).
local function onLogin()
    -- Remember each character's ruleset and faction for multi-character plans later.
    local state = charState()
    state.ruleset = DataFile.RulesetFromRules(Compat.RulesetFlags())
    state.faction = Compat.PlayerFaction()
    ns.Detect.OnLogin()
    pruneScans()
    ns.StepPanel.OnLogin()
    ns.PlanWindow.OnLogin()
    ns.MinimapButton.OnLogin()
    local check = DataFile.Check(FAHP_Data, Compat.Now())
    if not check.ok then
        ns.Notice(DataFile.ReasonText(check.reason))
    elseif check.stale then
        ns.Notice("Data is " .. DataFile.FormatAge(check.age) .. " old. Open Sync AH Data on your computer,"
            .. " then click Reload data.")
    end
    -- Once: travel times need Shortest Path Forever (the user wants the addon to point to it).
    -- Asked a few seconds after login: it publishes its API from its own PLAYER_LOGIN
    -- handling, which may run after ours (7 Dec 2026: the notice showed with it installed).
    Compat.After(5, function()
        -- Hidden with the chat messages, it isn't marked said: it shows if they're turned back on.
        if not Compat.TravelAvailable() and not ForeverAHPlannerDB.notices.spf
            and ns.Notice("Plans can count real travel times and start at the auction house nearest you with"
                .. " the Shortest Path Forever addon: " .. Compat.TRAVEL_URL .. " (the link is also on the"
                .. " plan window's Settings tab).") then
            ForeverAHPlannerDB.notices.spf = true
        end
    end)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("LOADING_SCREEN_DISABLED")
frame:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        if type(ForeverAHPlannerDB) ~= "table" or ForeverAHPlannerDB.version ~= DB_VERSION then
            ForeverAHPlannerDB = defaults()
        end
        ForeverAHPlannerDB.scans = ForeverAHPlannerDB.scans or {} -- added with 2s
        ForeverAHPlannerDB.trainers = ForeverAHPlannerDB.trainers or {} -- added with 2d part 2
        ForeverAHPlannerDB.places = ForeverAHPlannerDB.places or {} -- added with location-aware planning
        ForeverAHPlannerDB.notices = ForeverAHPlannerDB.notices or {}
        -- Settings added since the saved copy was made.
        local saved = ForeverAHPlannerDB.settings
        for k, v in pairs(defaults().settings) do
            if saved[k] == nil then
                saved[k] = v
            end
        end
        ns.debug = ForeverAHPlannerDB.debug == true
        self:UnregisterEvent("ADDON_LOADED")
        if Compat.IsLoggedIn() then
            onLogin()
        end
    elseif event == "PLAYER_LOGIN" then
        onLogin()
    elseif event == "LOADING_SCREEN_DISABLED" then
        ns.PlanWindow.Reopen()
    end
end)

SLASH_FOREVERAHPLANNER1 = "/fahp"
SlashCmdList.FOREVERAHPLANNER = handleSlash
