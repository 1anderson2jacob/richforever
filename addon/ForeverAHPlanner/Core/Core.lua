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
        chars = {},
        settings = {
            changeProfessions = "no", -- "no" | "alts" | "any"
            timeBudgetMinutes = 60, -- session length for the gold-per-hour plan
            maxCapitalCopper = 0, -- low-risk plan's capital cap; 0 = a quarter of your gold
            goldTargetCopper = 100 * 10000, -- quickest-gold target: profit to make, not a balance
            windowDays = 3, -- most-gold-by-deadline window
            travelMinutes = 8, -- round trip to a Blackwater AH from where you trade
        },
        -- AH scans per house key: { at, auctions, items, data (Planner/Scan.lua's encoding) },
        -- used while newer than the data file's snapshot of that house. scanAt: the last full
        -- scan requested (the AH allows one per 15 minutes).
        scans = {},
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

local lastKey, lastResult -- the last plans built, reused while nothing they depend on changed

--- Everything the planner needs from the game, then all four plans. Returns
--- { plans, env, own, footer } or { error = text }. Reuses the last plans while the data file,
--- house, gold and settings are unchanged (opening the window must not rebuild); `force`
--- (Replan) always rebuilds.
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
    local key = table.concat({ tostring(data.generatedAt), tostring(own.id), tostring(neutral and neutral.id),
        tostring(ownAt), tostring(neutralAt),
        table.concat(skipKeys, ","),
        Compat.PlayerMoney(), settings.goldTargetCopper, settings.windowDays, settings.maxCapitalCopper,
        settings.timeBudgetMinutes, settings.travelMinutes }, "|")
    if not force and key == lastKey and lastResult then
        return lastResult
    end
    local env = {
        data = data,
        own = own,
        neutral = neutral,
        gold = Compat.PlayerMoney(),
        goldTarget = settings.goldTargetCopper,
        windowDays = settings.windowDays,
        maxCapital = settings.maxCapitalCopper,
        sessionMinutes = settings.timeBudgetMinutes,
        travelMinutes = settings.travelMinutes,
        historyDays = data.historyDays or 0,
        learningDays = DataFile.LEARNING_DAYS,
        learning = check.learning,
        stale = check.stale,
        skip = skip,
    }
    local parts = { string.format("Data %s old, %d day%s of history", DataFile.FormatAge(check.age),
        env.historyDays, env.historyDays == 1 and "" or "s") }
    local now = Compat.Now()
    if ownAt then
        parts[#parts + 1] = "AH scanned " .. DataFile.FormatAge(now - ownAt) .. " ago"
    end
    if neutralAt then
        parts[#parts + 1] = "Blackwater scanned " .. DataFile.FormatAge(now - neutralAt) .. " ago"
    end
    parts[#parts + 1] = "gold " .. DataFile.FormatMoneyShort(env.gold)
    local footer = table.concat(parts, "  |  ")
    lastKey = key
    lastResult = { plans = ns.Plans.BuildAll(env), env = env, own = own, footer = footer }
    return lastResult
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

--- /fahp set [target|window|capital|session] <number>: the plans' inputs.
local SETTINGS = {
    target = { key = "goldTargetCopper", scale = 10000, min = 1, max = 1000000, unit = "gold",
        help = "profit the quickest-gold plan aims to make, on top of the gold you have" },
    window = { key = "windowDays", scale = 1, min = 1, max = 14, unit = "days", help = "most-gold plan's deadline" },
    capital = { key = "maxCapitalCopper", scale = 10000, min = 0, max = 1000000, unit = "gold",
        help = "low-risk plan's spending cap (0 = a quarter of your gold)" },
    session = { key = "timeBudgetMinutes", scale = 1, min = 5, max = 600, unit = "min", help = "gold-per-hour plan's session" },
    travel = { key = "travelMinutes", scale = 1, min = 0, max = 120, unit = "min",
        help = "round trip to your nearest Blackwater AH (Booty Bay, Gadgetzan, Everlook)" },
}
local SETTING_ORDER = { "target", "window", "capital", "session", "travel" }

local function setOption(arg)
    local settings = ForeverAHPlannerDB.settings
    local name, value = string.match(arg or "", "^(%a*)%s*(%S*)$")
    local def = SETTINGS[string.lower(name or "")]
    local n = tonumber(value)
    if not def or not n then
        for _, k in ipairs(SETTING_ORDER) do
            local d = SETTINGS[k]
            Compat.Print(string.format("/fahp set %s <%s>: %s (now %s)", k, d.unit, d.help, settings[d.key] / d.scale))
        end
        return
    end
    local _, message = ns.SetSetting(string.lower(name), n)
    Compat.Print(message)
end

--- A plan input in its unit (gold, days, minutes) and its definition { unit, min, max, help }.
function ns.GetSetting(name)
    local def = SETTINGS[name]
    return ForeverAHPlannerDB.settings[def.key] / def.scale, def
end

--- Set a plan input (target, window, capital, session, travel) in its unit. Returns ok and a
--- message to show.
function ns.SetSetting(name, n)
    local def = SETTINGS[name]
    if not def or type(n) ~= "number" then
        return false, "Enter a number."
    elseif n < def.min or n > def.max then
        return false, string.format("%s must be between %s and %s %s.", name, def.min, def.max, def.unit)
    end
    ForeverAHPlannerDB.settings[def.key] = math.floor(n * def.scale + 0.5)
    return true, string.format("%s set to %s %s.", name, n, def.unit)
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

local function handleSlash(msg)
    local cmd, arg = string.match(msg or "", "^%s*(%S*)%s*(.-)%s*$")
    cmd = string.lower(cmd or "")
    if cmd == "" or cmd == "status" then
        printStatus()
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
        Compat.Print("Debug output " .. (ns.debug and "on" or "off") .. ".")
        if ns.debug and #ns.StepPanel.unregistered > 0 then
            Compat.Print("Events this client doesn't know: " .. table.concat(ns.StepPanel.unregistered, ", "))
        end
    elseif cmd == "reset" then
        ForeverAHPlannerDB = defaults()
        Compat.Print("Saved settings reset.")
    else
        Compat.Print("Commands: /fahp status | /fahp plans [chat] | /fahp scan | /fahp step | /fahp stop | /fahp set"
            .. " | /fahp minimap | /fahp coins | /fahp ruleset <name|auto> | /fahp debug | /fahp reset")
    end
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
        -- Settings added since the saved copy was made.
        local saved = ForeverAHPlannerDB.settings
        for k, v in pairs(defaults().settings) do
            if saved[k] == nil then
                saved[k] = v
            end
        end
        self:UnregisterEvent("ADDON_LOADED")
    elseif event == "PLAYER_LOGIN" then
        -- Remember each character's ruleset and faction for multi-character plans later.
        local state = charState()
        state.ruleset = DataFile.RulesetFromRules(Compat.RulesetFlags())
        state.faction = Compat.PlayerFaction()
        pruneScans()
        ns.StepPanel.OnLogin()
        ns.PlanWindow.OnLogin()
        ns.MinimapButton.OnLogin()
        local check = DataFile.Check(FAHP_Data, Compat.Now())
        if not check.ok then
            Compat.Print(DataFile.ReasonText(check.reason))
        elseif check.stale then
            Compat.Print("Data is " .. DataFile.FormatAge(check.age) .. " old. Is fahp-sync running?")
        end
    elseif event == "LOADING_SCREEN_DISABLED" then
        ns.PlanWindow.Reopen()
    end
end)

SLASH_FOREVERAHPLANNER1 = "/fahp"
SlashCmdList.FOREVERAHPLANNER = handleSlash
