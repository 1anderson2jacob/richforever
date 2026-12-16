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
local trainerOpen, trainerPending, trainerSaid, nameIndex = false, false, nil, nil

local function debug(msg)
    if ns.debug then
        Compat.Print("|cff9d9d9ddebug:|r " .. msg)
    end
end

local function state()
    return ns.CharState()
end

--- Your bags (the backpack, four bags, the reagent bag). False when they hold what they did
--- (BAG_UPDATE_DELAYED fires for moves and splits too), so the plans aren't rebuilt for it.
function Detect.ReadBags()
    local slots = Compat.ContainerSlots(Compat.BagIds())
    if not slots then
        return false
    end
    local s, items = state(), ns.Holdings.Tally(slots)
    local same = s.bags and ns.Holdings.SameItems(s.bags.items, items)
    s.bags = { at = Compat.Now(), items = items }
    return not same
end

--- Your bank's tabs, and the warband bank's when it has any (account-wide). Only while open.
--- True when either's items changed, so opening the bank doesn't rebuild the plans by itself.
function Detect.ReadBank()
    local ownIds, warbandIds = Compat.BankIds()
    local changed = false
    local slots, size = Compat.ContainerSlots(ownIds)
    if slots and size > 0 then
        local s, items = state(), ns.Holdings.Tally(slots)
        changed = not ns.Holdings.SameItems(s.bank and s.bank.items, items)
        s.bank = { at = Compat.Now(), items = items }
        debug(string.format("bank read: %d slots, %d kinds%s", size, (ns.Holdings.Count(items)),
            changed and "" or " (no change)"))
    else
        debug("bank read: no bank tabs readable")
    end
    local wslots, wsize = Compat.ContainerSlots(warbandIds)
    if wslots and wsize > 0 then
        local old, items = ForeverAHPlannerDB.warband, ns.Holdings.Tally(wslots)
        changed = changed or not ns.Holdings.SameItems(old and old.items, items)
        ForeverAHPlannerDB.warband = { at = Compat.Now(), items = items }
    end
    return changed
end

--- The mailbox: attached items and gold (COD mail left out). Only while open. True when its
--- items changed (plans fetch from it; its gold they don't use), so opening it doesn't rebuild.
function Detect.ReadMail()
    local inbox = Compat.InboxContents()
    if not inbox then
        return false
    end
    local s, items = state(), ns.Holdings.Tally(inbox.slots)
    local same = ns.Holdings.SameItems(s.mail and s.mail.items, items)
    s.mail = { at = Compat.Now(), items = items, money = inbox.money, shown = inbox.shown, total = inbox.total }
    debug(string.format("mailbox read: %d of %d mails, %d kinds of item, %s%s", inbox.shown, inbox.total,
        (ns.Holdings.Count(items)), ns.DataFile.FormatMoneyShort(inbox.money), same and " (no change)" or ""))
    return not same
end

--- Saved for other characters' plans. Always false: the plan cache key has your gold already.
function Detect.ReadGold()
    local s = state()
    s.gold, s.goldAt = Compat.PlayerMoney(), Compat.Now()
    return false
end

--- Your professions from the skill list. True when one was added, dropped or moved rank:
--- SKILL_LINES_CHANGED also fires on weapon and defense skill-ups, which plans don't use.
function Detect.ReadProfessions()
    local list = Compat.Professions()
    if not list then
        return false
    end
    local s = state()
    local same = s.professions and ns.Holdings.SameProfessions(s.professions.list, list)
    s.professions = { at = Compat.Now(), list = list }
    return not same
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

--- The open trainer (2d part 2): each recipe it teaches, its cost and the skill it needs, saved
--- account-wide. Chat says what was recorded once per visit (again if names load later and
--- more match). Returns true when something was recorded.
function Detect.ReadTrainer()
    local reading, why = Compat.TrainerServices()
    if not reading then
        debug("trainer not read: " .. tostring(why))
        return false
    end
    if not reading.tradeskill then
        debug("trainer: not a profession trainer")
        return false
    end
    nameIndex = nameIndex or ns.Holdings.RecipeNameIndex(FAHP_Data, Compat.SpellName)
    ForeverAHPlannerDB.trainers = ForeverAHPlannerDB.trainers or {}
    local saved = ns.Holdings.SaveTrainer(ForeverAHPlannerDB.trainers, FAHP_Data, reading, nameIndex, Compat.Now(),
        ns.Holdings.Known(state()))
    local shown = {}
    for _, f in ipairs({ "available", "unavailable", "used" }) do
        if reading.filters[f] then
            shown[#shown + 1] = f
        end
    end
    debug(string.format("trainer: %d services listed (filters: %s)", #reading.services, table.concat(shown, ", ")))
    if not saved then
        debug("trainer: no service matched a recipe in the data file")
        return false
    end
    -- Where this profession's trainer stands (location-aware planning, Part B).
    if saved.skillLine then
        ForeverAHPlannerDB.places = ForeverAHPlannerDB.places or {}
        ns.Travel.Record(ForeverAHPlannerDB.places, "trainer", nil, Compat.PlayerPosition(), Compat.Now(),
            { npc = Compat.NpcName(), skillLine = saved.skillLine })
    end
    for _, name in ipairs(saved.unmatched) do
        debug("trainer: not matched to a recipe: " .. name)
    end
    for _, name in ipairs(saved.unclear) do
        debug("trainer: two recipes share this name, left out: " .. name)
    end
    if trainerSaid ~= saved.matched then
        trainerSaid = saved.matched
        local note = ""
        if reading.filters.unavailable == false then
            note = " Tick 'Unavailable' in the trainer's filter to record the recipes you can't learn yet too."
        end
        local ranks = {}
        for _, r in ipairs(saved.ranks or {}) do
            ranks[#ranks + 1] = string.format("%s for %s", ns.Ranks.NAMES[r.tier] or "a rank",
                ns.DataFile.FormatMoneyShort(r.cost))
        end
        ns.Notice(string.format("Recorded the %s trainer: %d recipes with their cost and skill%s%s.%s",
            tostring(saved.name or "profession"), saved.matched,
            #saved.unmatched + #saved.unclear > 0
                and string.format(" (%d not matched)", #saved.unmatched + #saved.unclear) or "",
            #ranks > 0 and (", and the rank " .. table.concat(ranks, ", ")) or "", note))
    end
    return true
end

--- The trainer's names may arrive after it opens; read once they settle.
local function readTrainerSoon()
    if trainerPending or not trainerOpen then
        return false
    end
    trainerPending = true
    Compat.After(0.5, function()
        trainerPending = false
        if trainerOpen and Detect.ReadTrainer() then
            Detect.version = Detect.version + 1 -- plans may now train these
        end
    end)
    return false
end

--- This character's cooldowns from the spell API, read when they're used (plans, /fahp status,
--- /fahp recipes), so no profession window is needed and casts made while the addon was off
--- count. Only known recipes (read from a profession window once). True when a saved cooldown
--- changed.
function Detect.ReadSpellCooldowns()
    local readings, changed = ns.Holdings.ReadSpellCooldowns(state(), FAHP_Data, Compat.SpellCooldown, Compat.Now())
    if ns.debug then
        for _, r in ipairs(readings) do
            debug(string.format("spell cooldown %s: %s", Compat.SpellName(r.spellId) or r.spellId,
                r.left > 0 and (ns.DataFile.FormatAge(r.left) .. " left") or "ready"))
        end
    end
    if changed > 0 then
        Detect.version = Detect.version + 1
    end
    return changed > 0
end

--- What plans, /fahp status and /fahp recipes need from the game, read when they're used:
--- professions, known recipes (the spell API: no profession window needed, and recipes learned
--- while the addon was off count), their cooldowns, and bank counts (no bank visit needed).
function Detect.ReadFromGame()
    -- A rank read here first would make the SKILL_LINES_CHANGED that follows look like no change.
    if Detect.ReadProfessions() then
        Detect.version = Detect.version + 1
    end
    local s, now = state(), Compat.Now()
    if ns.Holdings.ReadKnownSpells(s, FAHP_Data, Compat.KnowsSpell, now) then
        Detect.version = Detect.version + 1
        debug("known recipes changed (read from the spell API)")
    end
    Detect.ReadSpellCooldowns()
    if ns.Holdings.RefreshBank(s, FAHP_Data, Compat.BankCount, Compat.ItemClass, now) then
        Detect.version = Detect.version + 1
        debug("bank counts changed (read away from the bank)")
    end
end

--- Every data-file item's bank count, once after login, a few hundred items a frame (7,096
--- items took 103 ms in one go, measured in game 11 Dec 2026: too slow for every plan). That
--- catches anything deposited while the addon was off; within a session the bank only changes
--- while it's open, and the addon reads it then.
Detect.SWEEP_PER_FRAME = 500
function Detect.SweepBank()
    local data = FAHP_Data
    if not (data and data.static) then
        return
    end
    local ids = {}
    for key in pairs(data.static) do
        ids[#ids + 1] = tonumber(key)
    end
    local counts, i = {}, 0
    local function step()
        for _ = 1, Detect.SWEEP_PER_FRAME do
            i = i + 1
            local id = ids[i]
            if not id then
                local changed = ns.Holdings.RefreshBank(state(), data, function(item)
                    if counts[item] ~= nil then
                        return counts[item]
                    end
                    return Compat.BankCount(item)
                end, Compat.ItemClass, Compat.Now(), ids)
                local found = 0
                for _, n in pairs(counts) do
                    found = found + (n > 0 and 1 or 0)
                end
                debug(string.format("bank counted after login: %d items asked, %d kinds in the bank%s", #ids, found,
                    changed and ", counts changed" or ", no change"))
                if changed then
                    Detect.version = Detect.version + 1
                end
                return
            end
            local n = Compat.BankCount(id)
            if n == nil then
                debug("bank not counted: the client can't say")
                return
            end
            counts[id] = n
        end
        Compat.After(0, step) -- the next frame
    end
    step()
end

--- At login (Core.lua's PLAYER_LOGIN): gold, bags, professions; the bank's counts soon after.
function Detect.OnLogin()
    Detect.ReadGold()
    Detect.ReadBags()
    Detect.ReadProfessions()
    Compat.After(5, Detect.SweepBank) -- once the client has settled after login
end

local handlers = {}

function handlers.BAG_UPDATE_DELAYED()
    local changed = Detect.ReadBags()
    if bankOpen then
        changed = Detect.ReadBank() or changed
    end
    return changed
end

handlers.PLAYER_MONEY = Detect.ReadGold
handlers.SKILL_LINES_CHANGED = Detect.ReadProfessions

--- Record where an auction house (`kind` "ah") or your bank ("bank") is: where you stand as it
--- opens (location-aware planning; Planner/Travel.lua). Chat says so for a new AH. Returns true
--- for a new place (plans may now be timed from it).
function Detect.RecordPlace(kind)
    local faction
    if kind == "ah" then
        local side = Compat.AuctionHouseSide()
        if not side then
            return false
        end
        faction = side == "own" and Compat.PlayerFaction() or "Blackwater"
    end
    ForeverAHPlannerDB.places = ForeverAHPlannerDB.places or {}
    local pos = Compat.PlayerPosition()
    if pos and faction == "Blackwater" and pos.sub then
        pos.name = pos.sub -- a goblin town in its zone: "Booty Bay", not "Stranglethorn Vale"
    end
    local place, new = ns.Travel.Record(ForeverAHPlannerDB.places, kind, faction, pos, Compat.Now())
    if new and kind == "ah" then
        ns.Notice(string.format("Recorded the %s AH%s, for travel times.", faction,
            place.name and (" in " .. place.name) or ""))
    end
    return new
end

function handlers.AUCTION_HOUSE_SHOW()
    return Detect.RecordPlace("ah")
end

--- A merchant: where it stands and what it sells, so plans buy vendor reagents where they're
--- sold (location-aware planning, Part B). Its name may be unreadable (a secret value on
--- Forever): then it's "a vendor" there. Read again on MERCHANT_UPDATE, in case its list came
--- late (7 Dec 2026: nothing was recorded at the first vendor tried). True for a new merchant.
local merchantOpen = false
function Detect.ReadMerchant()
    local items = Compat.MerchantItems()
    if not (items and next(items)) then
        debug("merchant: no items read")
        return false
    end
    local pos = Compat.PlayerPosition()
    if not pos then
        debug("merchant: no position")
        return false
    end
    ForeverAHPlannerDB.places = ForeverAHPlannerDB.places or {}
    local _, new = ns.Travel.Record(ForeverAHPlannerDB.places, "merchant", nil, pos, Compat.Now(),
        { npc = Compat.NpcName(), items = items })
    return new
end

function handlers.MERCHANT_SHOW()
    merchantOpen = true
    return Detect.ReadMerchant()
end

function handlers.MERCHANT_UPDATE()
    return merchantOpen and Detect.ReadMerchant() or false
end

function handlers.MERCHANT_CLOSED()
    merchantOpen = false
    return false
end

-- Opening and closing the bank or the mailbox changes nothing plans use: only what's read in
-- it does (and a bank recorded where it wasn't before).
function handlers.BANKFRAME_OPENED()
    bankOpen = true
    local new = Detect.RecordPlace("bank")
    return Detect.ReadBank() or new
end

function handlers.PLAYERBANKSLOTS_CHANGED()
    return bankOpen and Detect.ReadBank() or false
end

function handlers.BANKFRAME_CLOSED()
    bankOpen = false
    return false
end

function handlers.MAIL_SHOW()
    mailOpen = true
    return false
end

function handlers.MAIL_INBOX_UPDATE()
    return mailOpen and Detect.ReadMail() or false
end

function handlers.MAIL_CLOSED()
    mailOpen = false
    return false
end

function handlers.TRAINER_SHOW()
    trainerOpen, trainerSaid = true, nil
    return readTrainerSoon()
end

handlers.TRAINER_SERVICE_INFO_NAME_UPDATE = readTrainerSoon

function handlers.TRAINER_CLOSED()
    trainerOpen = false
    return false
end

handlers.TRADE_SKILL_SHOW = readRecipesSoon
handlers.TRADE_SKILL_LIST_UPDATE = readRecipesSoon
handlers.TRADE_SKILL_DATA_SOURCE_CHANGED = readRecipesSoon

function handlers.NEW_RECIPE_LEARNED(spellId)
    if spellId and ns.Holdings.Learned(state(), FAHP_Data, spellId) then
        debug("learned recipe " .. tostring(Compat.SpellName(spellId) or spellId))
    end
end

local lastCast = {} -- per skill line: { chance, rank } of the last craft, for the skill-up log

--- Check the skill-up formula against your crafting (2d part 2): a craft's skill-up shows in the
--- skill list by your next craft in that profession, so each craft is logged with whether the
--- skill rose before the next one (ForeverAHPlannerDB.skillups; /fahp skillups).
local function logSkillUp(spellId)
    local r = ns.Holdings.Recipe(FAHP_Data, spellId)
    if not (r and (r.gray or 0) > 0) then
        return
    end
    local rank, max
    for _, p in ipairs(Compat.Professions() or {}) do
        if tonumber(p.skillLine) == r.skillLine then
            rank, max = tonumber(p.rank), tonumber(p.max)
        end
    end
    if not rank then
        return
    end
    if max and rank >= max then
        -- At its maximum no craft can raise it (6 Dec 2026: Heavy Silk Bandages at First Aid
        -- 225/225 filled the 25% bucket with 264 crafts and 8 skill-ups). Not logged.
        lastCast[r.skillLine] = nil
        return
    end
    local prev = lastCast[r.skillLine]
    if prev then
        ForeverAHPlannerDB.skillups = ForeverAHPlannerDB.skillups or {}
        ns.Holdings.LogSkillUp(ForeverAHPlannerDB.skillups, prev.chance, rank > prev.rank)
    end
    lastCast[r.skillLine] = { chance = ns.Leveling.Chance(r, rank), rank = rank }
end

--- A transmute (or other recipe with a cooldown) cast starts the cooldown of its whole category.
--- Returns false for every other cast (most of them), so plans aren't rebuilt for nothing.
function handlers.UNIT_SPELLCAST_SUCCEEDED(unit, _, spellId)
    if unit == "player" and spellId then
        logSkillUp(spellId)
    end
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
