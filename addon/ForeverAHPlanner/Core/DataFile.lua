-- Reads and validates the FAHP_Data table written by the collector.
-- Pure Lua 5.1: no WoW API calls, so it runs in the offline test runner.

local _, ns = ...
ns = ns or {}

local DataFile = {}
ns.DataFile = DataFile

-- Highest data-file major version this addon understands. Must match FORMAT_VERSION in
-- packages/shared/src/format.ts; a newer file means "update the addon", never a guess.
DataFile.SUPPORTED_MAJOR = 1
DataFile.STALE_AFTER = 6 * 3600
DataFile.LEARNING_DAYS = 3

--- Check a loaded data table. Returns a status table:
--- { ok = bool, reason = string|nil, age = seconds|nil, stale = bool, learning = bool }
function DataFile.Check(data, now)
    if type(data) ~= "table" then
        return { ok = false, reason = "no-data" }
    end
    if type(data.version) ~= "number" then
        return { ok = false, reason = "corrupt" }
    end
    if data.version > DataFile.SUPPORTED_MAJOR then
        return { ok = false, reason = "addon-outdated" }
    end
    if data.version < DataFile.SUPPORTED_MAJOR then
        return { ok = false, reason = "data-outdated" }
    end
    if type(data.houses) ~= "table" or type(data.itemFields) ~= "table" then
        return { ok = false, reason = "corrupt" }
    end
    local age = now - (data.generatedAt or 0)
    return {
        ok = true,
        age = age,
        stale = age > DataFile.STALE_AFTER,
        learning = (data.historyDays or 0) < DataFile.LEARNING_DAYS,
    }
end

local REASONS = {
    ["no-data"] = "No data file yet. Run fahp-sync on Windows, then /reload.",
    ["corrupt"] = "The data file is damaged. Wait for the next sync, then /reload.",
    ["addon-outdated"] = "The data file is newer than this addon understands. Please update the addon.",
    ["data-outdated"] = "The data file is from an older collector. Update the server, then sync again.",
}

function DataFile.ReasonText(reason)
    return REASONS[reason] or tostring(reason)
end

--- Map of field name -> array position, built from the file's own header row.
function DataFile.FieldIndex(data)
    local idx = {}
    for i, name in ipairs(data.itemFields) do
        idx[name] = i
    end
    return idx
end

--- Named view of one item row, e.g. DataFile.Item(data, house, "2589").mv
function DataFile.Item(data, house, itemKey)
    local row = house and house.items and house.items[itemKey]
    if not row then
        return nil
    end
    local out = {}
    for i, name in ipairs(data.itemFields) do
        out[name] = row[i]
    end
    return out
end

--- Sorted list of rulesets present in the file.
function DataFile.Rulesets(data)
    local seen, list = {}, {}
    for _, house in pairs(data.houses) do
        if house.ruleset and not seen[house.ruleset] then
            seen[house.ruleset] = true
            list[#list + 1] = house.ruleset
        end
    end
    table.sort(list)
    return list
end

--- Ruleset slug from the client's game-rule flags (C_GameRules.IsGameRuleActive of
--- Enum.GameRule.HardcoreRuleset / RPRuleset / PvPRuleset). Returns nil when the flags are
--- unavailable. Verified in game: PvP (PvP flag only). Inferred: the other rows.
function DataFile.RulesetFromRules(hardcore, rp, pvp)
    if hardcore == nil and rp == nil and pvp == nil then
        return nil
    end
    if hardcore then
        return "hardcore"
    elseif rp and pvp then
        return "rp-pvp"
    elseif rp then
        return "rp"
    elseif pvp then
        return "pvp"
    end
    return "normal"
end

--- House key for a ruleset and faction ("Alliance"/"Horde"/"Neutral" or lower-case keys).
function DataFile.HouseKey(ruleset, faction)
    local f = string.lower(faction or "")
    if f == "neutral" then
        f = "blackwater"
    end
    return ruleset .. "-" .. f
end

--- Resolve the houses a character trades on: their faction house and the Blackwater house.
--- `ruleset` may be nil when the file holds exactly one ruleset.
function DataFile.HousesFor(data, ruleset, faction)
    if not ruleset then
        local list = DataFile.Rulesets(data)
        if #list == 1 then
            ruleset = list[1]
        else
            return nil, nil, "ruleset-unknown"
        end
    end
    local own = data.houses[DataFile.HouseKey(ruleset, faction)]
    local neutral = data.houses[DataFile.HouseKey(ruleset, "blackwater")]
    if not own then
        return nil, neutral, "house-missing"
    end
    return own, neutral, nil, ruleset
end

--- "3h 12m", "45m", "2d 4h"
function DataFile.FormatAge(seconds)
    seconds = math.max(0, math.floor(seconds))
    local d = math.floor(seconds / 86400)
    local h = math.floor((seconds % 86400) / 3600)
    local m = math.floor((seconds % 3600) / 60)
    if d > 0 then
        return string.format("%dd %dh", d, h)
    elseif h > 0 then
        return string.format("%dh %dm", h, m)
    end
    return string.format("%dm", m)
end

--- Copper -> "12g 34s 56c" (zero coins left out: "1g", "9s", "1g 5c")
function DataFile.FormatMoney(copper)
    copper = math.floor(copper + 0.5)
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    -- Exact, but without zero coins ("1g", "9s", "1g 5c"), as Blizzard's money text does.
    local parts = {}
    if g > 0 then
        parts[#parts + 1] = g .. "g"
    end
    if s > 0 then
        parts[#parts + 1] = s .. "s"
    end
    if c > 0 or #parts == 0 then
        parts[#parts + 1] = c .. "c"
    end
    return table.concat(parts, " ")
end

--- Copper -> two most significant units, dropping a zero second unit: "12g 34s", "100g",
--- "34s 56c", "22s", "56c" (negative keeps its sign).
function DataFile.FormatMoneyShort(copper)
    local sign = copper < 0 and "-" or ""
    copper = math.floor(math.abs(copper) + 0.5)
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    if g > 0 then
        return s > 0 and string.format("%s%dg %ds", sign, g, s) or string.format("%s%dg", sign, g)
    elseif s > 0 then
        return c > 0 and string.format("%s%ds %dc", sign, s, c) or string.format("%s%ds", sign, s)
    end
    return string.format("%s%dc", sign, c)
end

return DataFile
