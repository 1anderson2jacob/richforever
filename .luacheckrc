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
  "AuctionHouseFrame",
  "C_AuctionHouse",
  "C_GameRules",
  "C_Item",
  "C_Timer",
  "C_UI",
  "CreateFrame",
  "DEFAULT_CHAT_FRAME",
  "Enum",
  "GetCursorPosition",
  "GetMoney",
  "GetRealmName",
  "GameTooltip",
  "GetServerTime",
  "MenuUtil",
  "Minimap",
  "ReloadUI",
  "UIParent",
  "UISpecialFrames",
  "UnitExists",
  "UnitFactionGroup",
  "UnitName",
  "time",
}

files["addon/ForeverAHPlanner/tests/**"] = {
  std = "+lua51",
  globals = { "FAHP_Data" },
}
