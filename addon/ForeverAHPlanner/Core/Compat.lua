-- Every WoW API call the addon makes goes through here, so a client patch that renames or
-- removes a function is fixed in one place. Forever (interface 16001) removed several old
-- globals (GetItemInfo, GetMouseFocus, ...); use C_Item and the Settings API instead.

local _, ns = ...

local Compat = {}
ns.Compat = Compat

function Compat.Now()
    if GetServerTime then
        return GetServerTime()
    end
    return time()
end

--- "Alliance", "Horde" or "Neutral"
function Compat.PlayerFaction()
    return (UnitFactionGroup("player"))
end

--- The character's ruleset flags: hardcore, rp, pvp (booleans), or nothing when the client
--- lacks the game-rule API. Rulesets replace realms on Forever; GetRealmName() is empty there.
function Compat.RulesetFlags()
    if not (C_GameRules and C_GameRules.IsGameRuleActive and Enum and Enum.GameRule) then
        return
    end
    local R = Enum.GameRule
    local function active(rule)
        if rule == nil then
            return false
        end
        local ok, on = pcall(C_GameRules.IsGameRuleActive, rule)
        return ok and on == true
    end
    return active(R.HardcoreRuleset), active(R.RPRuleset), active(R.PvPRuleset)
end

function Compat.CharacterKey()
    local name = UnitName("player") or "?"
    local realm = GetRealmName and GetRealmName() or ""
    return name .. "-" .. realm
end

function Compat.PlayerMoney()
    return GetMoney()
end

function Compat.ItemName(itemId)
    if C_Item and C_Item.GetItemNameByID then
        return C_Item.GetItemNameByID(itemId)
    end
    return nil
end

function Compat.Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99Forever AH Planner|r: " .. tostring(msg))
end

return Compat
