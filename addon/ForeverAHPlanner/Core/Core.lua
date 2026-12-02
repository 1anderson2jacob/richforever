-- Addon bootstrap: saved variables, data-file check on login, slash commands.
-- Planning and the step UI arrive in roadmap phase 2.

local ADDON_NAME, ns = ...
local Compat, DataFile = ns.Compat, ns.DataFile

local DB_VERSION = 1

local function defaults()
    return {
        version = DB_VERSION,
        -- Per character ("Name-Realm"): { ruleset, faction } seen at login, plus
        -- rulesetOverride when set with /fahp ruleset.
        chars = {},
        settings = {
            changeProfessions = "no", -- "no" | "alts" | "any"
            timeBudgetMinutes = 60,
            maxCapitalCopper = 0, -- 0 = no cap
        },
    }
end

local function charState()
    local key = Compat.CharacterKey()
    local chars = ForeverAHPlannerDB.chars
    chars[key] = chars[key] or {}
    return chars[key]
end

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
        Compat.Print("Plans arrive in the next phase. /fahp status shows what data is loaded.")
    elseif cmd == "ruleset" then
        setRuleset(string.lower(arg))
    elseif cmd == "reset" then
        ForeverAHPlannerDB = defaults()
        Compat.Print("Saved settings reset.")
    else
        Compat.Print("Commands: /fahp status | /fahp plans | /fahp ruleset <name|auto> | /fahp reset")
    end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        if type(ForeverAHPlannerDB) ~= "table" or ForeverAHPlannerDB.version ~= DB_VERSION then
            ForeverAHPlannerDB = defaults()
        end
        self:UnregisterEvent("ADDON_LOADED")
    elseif event == "PLAYER_LOGIN" then
        -- Remember each character's ruleset and faction for multi-character plans later.
        local state = charState()
        state.ruleset = DataFile.RulesetFromRules(Compat.RulesetFlags())
        state.faction = Compat.PlayerFaction()
        local check = DataFile.Check(FAHP_Data, Compat.Now())
        if not check.ok then
            Compat.Print(DataFile.ReasonText(check.reason))
        elseif check.stale then
            Compat.Print("Data is " .. DataFile.FormatAge(check.age) .. " old. Is fahp-sync running?")
        end
    end
end)

SLASH_FOREVERAHPLANNER1 = "/fahp"
SlashCmdList.FOREVERAHPLANNER = handleSlash
