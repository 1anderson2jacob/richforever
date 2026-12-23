-- luacheck config for the addon (WoW runs Lua 5.1).
std = "lua51"
max_line_length = 140
codes = true

exclude_files = {
  "addon/ForeverAHPlanner/Data/**",
  "addon/ForeverAHPlanner/tests/fixtures/**",
}

-- Globals the addon defines.
globals = {
  "FAHP_Data",
  "ForeverAHPlannerDB",
  "SLASH_FOREVERAHPLANNER1",
  "SlashCmdList",
}

-- WoW API the addon reads. Add here when Compat.lua starts using something new.
read_globals = {
  "ATTACHMENTS_MAX_RECEIVE",
  "BankFrame",
  "IsInInstance",
  "ObjectiveTrackerHeaderFont",
  "ObjectiveTrackerLineFont",
  "UnitAffectingCombat",
  -- Trainer window (2d part 2): globals, not C_Trainer.
  "GetNumTrainerServices",
  "GetTrainerServiceInfo",
  "GetTrainerServiceCost",
  "GetTrainerServiceSkillReq",
  "GetTrainerServiceTypeFilter",
  "GetTrainerServiceStepIndex",
  "IsTradeskillTrainer",
  "C_Container",
  "C_Spell",
  "C_Reputation",
  "GetFactionInfoByID",
  "C_TradeSkillUI",
  "EventRegistry",
  "ProfessionsFrame",
  "ProfessionsFrame_LoadUI",
  "GetInboxHeaderInfo",
  "GetInboxItem",
  "GetInboxItemLink",
  "GetInboxNumItems",
  "GetProfessionInfo",
  "GetProfessions",
  "AuctionHouseFrame",
  "AuctionHouseFrameDisplayMode",
  "C_AuctionHouse",
  -- Location-aware planning: your position, and Shortest Path Forever (optional dependency).
  "C_AddOns",
  "C_Map",
  "C_MerchantFrame",
  "GetMerchantItemID",
  "GetMerchantItemInfo",
  "GetMerchantNumItems",
  "GetSubZoneText",
  "issecretvalue",
  "ShortestPathForever",
  "C_GameRules",
  "C_Item",
  "C_Timer",
  "C_UI",
  "ChatFrameUtil",
  "CreateFrame",
  "DEFAULT_CHAT_FRAME",
  "Enum",
  "GetCursorPosition",
  "GetMoney",
  "GetRealmName",
  "GameTooltip",
  "GetServerTime",
  "GetSpellCooldown",
  "GetTime",
  "IsLoggedIn",
  "IsPlayerSpell",
  "IsShiftKeyDown",
  "Menu",
  "MenuUtil",
  "Minimap",
  "ReloadUI",
  "UIParent",
  "UISpecialFrames",
  "UnitExists",
  "UnitFactionGroup",
  "UnitName",
  "UnitLevel",
  "debugprofilestop",
  "time",
}

files["addon/ForeverAHPlanner/tests/**"] = {
  std = "+lua51",
  globals = { "FAHP_Data" },
}
