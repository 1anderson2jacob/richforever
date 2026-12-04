-- Detection (phase 2c, part 1): reads what this character holds and can craft, and saves it
-- per character so plans (2c part 2) and other characters' plans can use it. Bags and gold are
-- read at login and whenever they change; the bank and the mailbox only while open (the
-- client has nothing to read otherwise), so each reading keeps its time; professions at login;
-- known recipes and their cooldowns when you open a profession window. All WoW calls go through
-- Compat; Planner/Holdings.lua does the tallying.

local _, ns = ...
local Compat = ns.Compat

local Detect = {}
ns.Detect = Detect

local bankOpen, mailOpen = false, false
local recipesPending = false

local function debug(msg)
    if ns.debug then
        Compat.Print("|cff9d9d9ddebug:|r " .. msg)
    end
end

local function state()
    return ns.CharState()
end

--- Your bags (the backpack, four bags, the reagent bag).
function Detect.ReadBags()
    local slots = Compat.ContainerSlots(Compat.BagIds())
    if slots then
        state().bags = { at = Compat.Now(), items = ns.Holdings.Tally(slots) }
    end
end

--- Your bank's tabs, and the warband bank's when it has any (account-wide). Only while open.
function Detect.ReadBank()
    local ownIds, warbandIds = Compat.BankIds()
    local slots, size = Compat.ContainerSlots(ownIds)
    if slots and size > 0 then
        local items = ns.Holdings.Tally(slots)
        state().bank = { at = Compat.Now(), items = items }
        debug(string.format("bank read: %d slots, %d kinds", size, (ns.Holdings.Count(items))))
    else
        debug("bank read: no bank tabs readable")
    end
    local wslots, wsize = Compat.ContainerSlots(warbandIds)
    if wslots and wsize > 0 then
        ForeverAHPlannerDB.warband = { at = Compat.Now(), items = ns.Holdings.Tally(wslots) }
    end
end

--- The mailbox: attached items and gold (COD mail left out). Only while open.
function Detect.ReadMail()
    local inbox = Compat.InboxContents()
    if not inbox then
        return
    end
    local items = ns.Holdings.Tally(inbox.slots)
    state().mail = { at = Compat.Now(), items = items, money = inbox.money, shown = inbox.shown, total = inbox.total }
    debug(string.format("mailbox read: %d of %d mails, %d kinds of item, %s", inbox.shown, inbox.total,
        (ns.Holdings.Count(items)), ns.DataFile.FormatMoneyShort(inbox.money)))
end

function Detect.ReadGold()
    local s = state()
    s.gold, s.goldAt = Compat.PlayerMoney(), Compat.Now()
end

function Detect.ReadProfessions()
    local list = Compat.Professions()
    if list then
        state().professions = { at = Compat.Now(), list = list }
    end
end

--- The open profession window: its known recipes, and the cooldowns of those that have one.
function Detect.ReadRecipes()
    local reading, why = Compat.ProfessionWindow()
    if not reading then
        debug("profession window not read: " .. tostring(why))
        return
    end
    if #reading.known == 0 then
        debug(string.format("profession window %s (%s): no recipes known of %d listed", tostring(reading.name),
            tostring(reading.skillLine), reading.listed))
        return
    end
    local s, data, now = state(), FAHP_Data, Compat.Now()
    local inFile = ns.Holdings.SaveRecipes(s, data, reading, now)
    local cooldowns = 0
    for _, id in ipairs(reading.known) do
        local r = ns.Holdings.Recipe(data, id)
        if r and (r.cooldown or 0) > 0 then
            local left = Compat.RecipeCooldown(id)
            if left then
                ns.Holdings.SetCooldown(s, id, left, now)
                cooldowns = cooldowns + 1
                debug(string.format("cooldown %s: %s", Compat.SpellName(id) or id,
                    left > 0 and (ns.DataFile.FormatAge(left) .. " left") or "ready"))
            end
        end
    end
    debug(string.format("profession window %s (%s), skill %s/%s: %d known of %d listed, %d in the data file,"
        .. " %d cooldowns read", tostring(reading.name), tostring(reading.skillLine), tostring(reading.rank),
        tostring(reading.max), #reading.known, reading.listed, inFile, cooldowns))
end

--- The window fires several list updates as it fills; read once they settle.
local function readRecipesSoon()
    if recipesPending then
        return
    end
    recipesPending = true
    Compat.After(0.5, function()
        recipesPending = false
        Detect.ReadRecipes()
    end)
end

--- At login (Core.lua's PLAYER_LOGIN): gold, bags, professions.
function Detect.OnLogin()
    Detect.ReadGold()
    Detect.ReadBags()
    Detect.ReadProfessions()
end

local handlers = {}

function handlers.BAG_UPDATE_DELAYED()
    Detect.ReadBags()
    if bankOpen then
        Detect.ReadBank()
    end
end

handlers.PLAYER_MONEY = Detect.ReadGold
handlers.SKILL_LINES_CHANGED = Detect.ReadProfessions

function handlers.BANKFRAME_OPENED()
    bankOpen = true
    Detect.ReadBank()
end

function handlers.PLAYERBANKSLOTS_CHANGED()
    if bankOpen then
        Detect.ReadBank()
    end
end

function handlers.BANKFRAME_CLOSED()
    bankOpen = false
end

function handlers.MAIL_SHOW()
    mailOpen = true
end

function handlers.MAIL_INBOX_UPDATE()
    if mailOpen then
        Detect.ReadMail()
    end
end

function handlers.MAIL_CLOSED()
    mailOpen = false
end

handlers.TRADE_SKILL_SHOW = readRecipesSoon
handlers.TRADE_SKILL_LIST_UPDATE = readRecipesSoon
handlers.TRADE_SKILL_DATA_SOURCE_CHANGED = readRecipesSoon

function handlers.NEW_RECIPE_LEARNED(spellId)
    if spellId and ns.Holdings.Learned(state(), FAHP_Data, spellId) then
        debug("learned recipe " .. tostring(Compat.SpellName(spellId) or spellId))
    end
end

--- A transmute (or other recipe with a cooldown) cast starts the cooldown of its whole category.
--- Returns false for every other cast (most of them), so plans aren't rebuilt for nothing.
function handlers.UNIT_SPELLCAST_SUCCEEDED(unit, _, spellId)
    if unit == "player" and spellId and ns.Holdings.OnCast(state(), FAHP_Data, spellId, Compat.Now()) then
        debug("cooldown started: " .. tostring(Compat.SpellName(spellId) or spellId))
        return true
    end
    return false
end

-- Nothing to save into before ADDON_LOADED has set up the saved variables. Each reading bumps
-- Detect.version, so plans built from older holdings are rebuilt (Core.lua's cache key).
Detect.version = 0
local guarded = {}
for event, fn in pairs(handlers) do
    guarded[event] = function(...)
        if type(ForeverAHPlannerDB) == "table" and ForeverAHPlannerDB.chars and fn(...) ~= false then
            Detect.version = Detect.version + 1
        end
    end
end
Detect.unregistered = Compat.Listen(guarded)

return Detect
