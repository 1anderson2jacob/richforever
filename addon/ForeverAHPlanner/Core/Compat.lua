-- Every WoW API call the addon makes goes through here, so a client patch that renames or
-- removes a function is fixed in one place. Forever (interface 16001) removed several old
-- globals (GetItemInfo, GetMouseFocus, ...); use C_Item and the Settings API instead.

local _, ns = ...

local Compat = {}
ns.Compat = Compat

--- A clock in milliseconds for timing code (the game's debugprofilestop, else os.clock).
function Compat.Clock()
    if debugprofilestop then
        return debugprofilestop()
    end
    return os.clock() * 1000
end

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

--- The character's level, or nil.
function Compat.PlayerLevel()
    return UnitLevel and tonumber((UnitLevel("player"))) or nil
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
    if not C_Item then
        return nil
    end
    local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemId)
    if not name and C_Item.GetItemInfo then
        local ok, info = pcall(C_Item.GetItemInfo, itemId)
        name = ok and info or nil
    end
    return name
end

--- What a vendor pays for one `itemId`, as the game client has it (GetItemInfo's sell price), or
--- nil while the client hasn't loaded the item. `load`: ask the server for it then (one request
--- per item; without it, an item not loaded yet is left alone). The data file's vendor prices
--- come from Blizzard's API, which is wrong for some Forever items (8 Dec 2026: Bottled Screams,
--- 2g 50s there, 50s in game).
function Compat.ItemSellPrice(itemId, load)
    if not (C_Item and C_Item.GetItemInfo) then
        return nil
    end
    if not load and C_Item.IsItemDataCachedByID and not C_Item.IsItemDataCachedByID(itemId) then
        return nil
    end
    local ok, name, _, _, _, _, _, _, _, _, _, price = pcall(C_Item.GetItemInfo, itemId)
    if not ok or not name then
        return nil
    end
    return tonumber(price)
end

--- The item's icon (a file id), or the question-mark icon while the client doesn't have it.
function Compat.ItemIcon(itemId)
    local icon = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(itemId)
    return icon or "Interface\\Icons\\INV_Misc_QuestionMark"
end

--- Ask the client to load an item's data; GET_ITEM_INFO_RECEIVED fires when it arrives.
function Compat.RequestItem(itemId)
    if C_Item and C_Item.RequestLoadItemDataByID then
        pcall(C_Item.RequestLoadItemDataByID, itemId)
    end
end

--- The item's chat link, or nil (and a load request) while the client doesn't have it yet.
function Compat.ItemLink(itemId)
    if C_Item and C_Item.GetItemInfo then
        local ok, _, link = pcall(C_Item.GetItemInfo, itemId)
        if ok and link then
            return link
        end
    end
    Compat.RequestItem(itemId)
    return nil
end

--- How many of the item are in your bags (not the bank).
function Compat.ItemCount(itemId)
    if C_Item and C_Item.GetItemCount then
        local ok, n = pcall(C_Item.GetItemCount, itemId)
        if ok and type(n) == "number" then
            return n
        end
    end
    return 0
end

--- Units of an item in your bank (its tabs, not the warband bank), from anywhere: the client
--- knows the bank's contents away from it (checked in game 10 Dec 2026). nil when it can't say.
function Compat.BankCount(itemId)
    if not (C_Item and C_Item.GetItemCount) then
        return nil
    end
    local ok, all = pcall(C_Item.GetItemCount, itemId, true, false, false, false)
    if not (ok and type(all) == "number") then
        return nil
    elseif all == 0 then
        return 0 -- most items: one call
    end
    local okBags, bags = pcall(C_Item.GetItemCount, itemId)
    if not (okBags and type(bags) == "number") then
        return nil
    end
    return math.max(0, all - bags)
end

--- The item's class (Enum.ItemClass: 0 Consumable, 2 Weapon, 4 Armor, 7 Tradegoods, ...), from
--- static client data (no cache load needed), or nil.
function Compat.ItemClass(itemId)
    if not (C_Item and C_Item.GetItemInfoInstant) then
        return nil
    end
    local ok, _, _, _, _, _, classId = pcall(C_Item.GetItemInfoInstant, itemId)
    return ok and classId or nil
end

--- Container ids of your bags: the backpack, four bags, the reagent bag.
function Compat.BagIds()
    local B = Enum and Enum.BagIndex
    local last = (B and B.ReagentBag) or 5
    local ids = {}
    for i = 0, last do
        ids[#ids + 1] = i
    end
    return ids
end

--- Container ids of the character bank's tabs, and of the warband (account) bank's (Forever's
--- bank has tabs, Enum.BagIndex.CharacterBankTab_1..9; Blizzard_UIPanels_Game/Camelot/BankFrame.lua).
--- Readable only while the bank is open.
function Compat.BankIds()
    local B = Enum and Enum.BagIndex
    local own, warband = {}, {}
    if B then
        for i = 1, 9 do
            own[#own + 1] = B["CharacterBankTab_" .. i]
            warband[#warband + 1] = B["AccountBankTab_" .. i]
        end
    end
    return own, warband
end

--- Every filled slot of the containers `ids`: { itemId, link, count, bound, class }; and how many
--- slots the containers have (0: none readable). nil when the client lacks C_Container.
function Compat.ContainerSlots(ids)
    local C = C_Container
    if not (C and C.GetContainerNumSlots and C.GetContainerItemInfo) then
        return nil, 0
    end
    local slots, size = {}, 0
    for _, bag in ipairs(ids) do
        local n = C.GetContainerNumSlots(bag) or 0
        size = size + n
        for slot = 1, n do
            local info = C.GetContainerItemInfo(bag, slot)
            if info and info.itemID then
                slots[#slots + 1] = { itemId = info.itemID, link = info.hyperlink, count = info.stackCount or 1,
                    bound = info.isBound == true, class = Compat.ItemClass(info.itemID) }
            end
        end
    end
    return slots, size
end

--- The mailbox's items and gold, readable while it is open: { slots (as ContainerSlots), money,
--- shown, total }. COD mails are left out (theirs until paid). `total` can exceed `shown`: the
--- inbox shows at most 50 mails at a time.
function Compat.InboxContents()
    if not (GetInboxNumItems and GetInboxHeaderInfo and GetInboxItem) then
        return nil
    end
    local shown, total = GetInboxNumItems()
    local out = { slots = {}, money = 0, shown = shown or 0, total = total or shown or 0 }
    for i = 1, out.shown do
        local _, _, _, _, money, cod, _, itemCount = GetInboxHeaderInfo(i)
        if (cod or 0) == 0 then
            out.money = out.money + (money or 0)
            if (itemCount or 0) > 0 then
                for a = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
                    local _, itemId, _, count = GetInboxItem(i, a)
                    if itemId then
                        out.slots[#out.slots + 1] = { itemId = itemId, link = GetInboxItemLink and GetInboxItemLink(i, a),
                            count = count or 1, bound = false, class = Compat.ItemClass(itemId) }
                    end
                end
            end
        end
    end
    return out
end

--- Your professions and skill: { { name, skillLine, rank, max } } (primary, then first aid,
--- fishing, cooking), or nil when the client lacks the calls.
function Compat.Professions()
    if not (GetProfessions and GetProfessionInfo) then
        return nil
    end
    local list = {}
    -- Missing professions come back nil in their slot, so walk every slot (not ipairs).
    local slots = { GetProfessions() }
    for i = 1, 5 do
        local index = slots[i]
        if index then
            local name, _, rank, max, _, _, skillLine = GetProfessionInfo(index)
            if name then
                list[#list + 1] = { name = name, skillLine = skillLine, rank = rank, max = max }
            end
        end
    end
    return list
end

--- The open profession window's recipes, when it shows your own profession (not a linked,
--- guild or NPC one): { skillLine, name, rank, max, listed, known = { recipe spell ids } }.
--- nil and a reason otherwise. Recipe ids are spell ids (C_TradeSkillUI.GetRecipeInfo takes
--- recipeSpellID), the data file's recipe keys.
function Compat.ProfessionWindow()
    local T = C_TradeSkillUI
    if not (T and T.GetBaseProfessionInfo and T.GetRecipeInfo) then
        return nil, "no C_TradeSkillUI"
    end
    for _, check in ipairs({ "IsTradeSkillLinked", "IsTradeSkillGuild", "IsNPCCrafting" }) do
        if T[check] then
            local ok, yes = pcall(T[check])
            if ok and yes then
                return nil, "not your own (" .. check .. ")"
            end
        end
    end
    local ok, info = pcall(T.GetBaseProfessionInfo)
    if not (ok and type(info) == "table" and info.professionID) then
        return nil, "no profession info"
    end
    local list = (T.GetAllRecipeIDs and T.GetAllRecipeIDs()) or (T.GetFilteredRecipeIDs and T.GetFilteredRecipeIDs())
        or {}
    local known = {}
    for _, id in ipairs(list) do
        local r = T.GetRecipeInfo(id)
        if r and r.learned then
            known[#known + 1] = r.recipeID or id
        end
    end
    return { skillLine = info.professionID, name = info.professionName, rank = info.skillLevel,
        max = info.maxSkillLevel, listed = #list, known = known }
end

--- Show a recipe in the profession window, opening it on the recipe's profession, as the quest
--- tracker does for a tracked recipe (Blizzard_ProfessionsRecipeTracker, Forever's UI source).
--- True when the client was asked; else nil and why not.
function Compat.OpenRecipe(spellId)
    local T = C_TradeSkillUI
    if not (T and T.OpenRecipe) then
        return nil, "this client can't open recipes"
    end
    if Compat.InCombat() then
        return nil, "the game doesn't let addons open windows in combat" -- ShowUIPanel refuses
    end
    if T.IsRecipeProfessionLearned then
        local ok, learned = pcall(T.IsRecipeProfessionLearned, spellId)
        if ok and learned == false then
            return nil, "you don't have its profession"
        end
    end
    if not ProfessionsFrame and ProfessionsFrame_LoadUI then
        ProfessionsFrame_LoadUI() -- loaded on demand; it must be there to hear which recipe to show
    end
    if not pcall(T.OpenRecipe, spellId) then
        return nil, "the game refused"
    end
    -- Forever's window has a page listing your professions, which would stay over the recipe.
    local book = ProfessionsFrame and ProfessionsFrame.BookPage
    if book and book:IsShown() and EventRegistry then
        EventRegistry:TriggerEvent("Professions.ShowSelectedCraftingPage")
    end
    return true
end

--- Seconds left on a recipe's cooldown (0 = ready), or nil when the client can't say (the
--- profession window may need to be open).
function Compat.RecipeCooldown(spellId)
    local T = C_TradeSkillUI
    if not (T and T.GetRecipeCooldown) then
        return nil
    end
    local ok, left = pcall(T.GetRecipeCooldown, spellId)
    if not ok then
        return nil
    end
    return left or 0
end

--- Seconds left on a spell's cooldown (0 = ready) from the spell API, which needs no window
--- open, or nil when the client can't say. A shared cooldown (the transmutes) shows on each
--- spell in it; 2 s or less is the global cooldown, so ready.
function Compat.SpellCooldown(spellId)
    local function read()
        local start, duration
        if C_Spell and C_Spell.GetSpellCooldown then
            local info = C_Spell.GetSpellCooldown(spellId)
            if type(info) ~= "table" then
                return nil
            end
            start, duration = info.startTime, info.duration
        elseif GetSpellCooldown then
            start, duration = GetSpellCooldown(spellId)
        end
        if type(start) ~= "number" or type(duration) ~= "number" or not GetTime
            or (issecretvalue and (issecretvalue(start) or issecretvalue(duration))) then
            return nil
        end
        if start <= 0 or duration <= 2 then
            return 0
        end
        return math.max(0, start + duration - GetTime())
    end
    local ok, left = pcall(read)
    return ok and left or nil
end

--- Whether the character knows a spell (recipes are spells: IsPlayerSpell agreed with all 121
--- recipes read from the profession windows, checked in game 10 Dec 2026), or nil when the
--- client can't say.
function Compat.KnowsSpell(spellId)
    if not IsPlayerSpell then
        return nil
    end
    local ok, known = pcall(IsPlayerSpell, spellId)
    if not ok then
        return nil
    end
    return known == true
end

--- Your standing with a faction, counted as recipe items count it: 0 Hated .. 3 Neutral, 4 Friendly
--- .. 7 Exalted (the client's `reaction` - 1); nil when the client can't say.
function Compat.FactionStanding(factionId)
    local reaction
    if C_Reputation and C_Reputation.GetFactionDataByID then
        local ok, d = pcall(C_Reputation.GetFactionDataByID, factionId)
        reaction = ok and type(d) == "table" and d.reaction or nil
    elseif GetFactionInfoByID then
        local ok, _, _, standing = pcall(GetFactionInfoByID, factionId)
        reaction = ok and standing or nil
    end
    if type(reaction) ~= "number" or (issecretvalue and issecretvalue(reaction)) or reaction < 1 or reaction > 8 then
        return nil
    end
    return reaction - 1
end

--- True once the character is in the world: the addon was loaded after login (PLAYER_LOGIN
--- has already fired, so Core runs its login work at ADDON_LOADED instead).
function Compat.IsLoggedIn()
    return IsLoggedIn ~= nil and IsLoggedIn() == true
end

--- A spell's name ("Transmute: Arcanite"), or nil.
function Compat.SpellName(spellId)
    if C_Spell and C_Spell.GetSpellName then
        local ok, name = pcall(C_Spell.GetSpellName, spellId)
        return ok and name or nil
    end
    return nil
end

--- How long a cast of `spellId` takes, in seconds, or nil when the client doesn't say.
function Compat.CastSeconds(spellId)
    if C_Spell and C_Spell.GetSpellInfo then
        local ok, info = pcall(C_Spell.GetSpellInfo, spellId)
        local ms = ok and type(info) == "table" and info.castTime
        return type(ms) == "number" and ms / 1000 or nil
    end
    return nil
end

--- The open trainer's services as its window lists them (its type filters decide which):
--- { tradeskill (a profession trainer), filters = { available, unavailable, used = shown? },
---   services = { { name, type ("available" | "unavailable" | "used"), cost (copper), skill
---   (profession name, or nil), level (skill needed), step (the profession's next rank),
---   charLevel (character level needed, or nil), subtext (e.g. "Artisan", or nil) } } },
--- or nil and why. Trainer services carry no spell id: Planner/Holdings matches them by name.
function Compat.TrainerServices()
    if not (GetNumTrainerServices and GetTrainerServiceInfo) then
        return nil, "no trainer API"
    end
    local filters = {}
    for _, f in ipairs({ "available", "unavailable", "used" }) do
        if GetTrainerServiceTypeFilter then
            local ok, on = pcall(GetTrainerServiceTypeFilter, f)
            filters[f] = ok and on and true or false
        end
    end
    local stepIndex = GetTrainerServiceStepIndex and GetTrainerServiceStepIndex() or nil
    local services = {}
    local ok, err = pcall(function()
        for i = 1, GetNumTrainerServices() do
            local name, kind, _, charLevel, subtext = GetTrainerServiceInfo(i)
            if name and name ~= "" and kind ~= "header" then
                local cost = GetTrainerServiceCost and GetTrainerServiceCost(i) or 0
                local skill, level
                if GetTrainerServiceSkillReq then
                    skill, level = GetTrainerServiceSkillReq(i)
                end
                services[#services + 1] = { name = name, type = kind, cost = tonumber(cost) or 0, skill = skill,
                    level = tonumber(level) or 0, step = (i == stepIndex) or nil, charLevel = tonumber(charLevel),
                    subtext = type(subtext) == "string" and subtext ~= "" and subtext or nil }
            end
        end
    end)
    if not ok then
        return nil, tostring(err)
    end
    local tradeskill = false
    if IsTradeskillTrainer then
        local okT, yes = pcall(IsTradeskillTrainer)
        tradeskill = okT and yes and true or false
    end
    return { tradeskill = tradeskill, filters = filters, services = services }
end

--- An event frame calling handlers[event](...) for each event in `handlers`. Each event is
--- registered on its own: the client raises an error for an event it doesn't know, and one bad
--- name must not leave the rest unregistered. Returns the names it couldn't register.
function Compat.Listen(handlers)
    local f = CreateFrame("Frame")
    local failed = {}
    for event in pairs(handlers) do
        if not pcall(f.RegisterEvent, f, event) then
            failed[#failed + 1] = event
        end
    end
    table.sort(failed)
    f:SetScript("OnEvent", function(_, event, ...)
        handlers[event](...)
    end)
    return failed
end

--- Which house the open auction window belongs to, from the auctioneer's faction: "own" when
--- it is yours, "neutral" for the goblin (Blackwater) auctioneers, nil when there's no
--- auctioneer to ask.
function Compat.AuctionHouseSide()
    if not (UnitExists and UnitExists("npc")) then
        return nil
    end
    local npc = UnitFactionGroup("npc")
    if npc ~= nil and npc == UnitFactionGroup("player") then
        return "own"
    end
    return "neutral"
end

--- Whether the AH's throttled message queue takes a query now. Clients without the call:
--- assume yes.
function Compat.AHThrottleReady()
    local AH = C_AuctionHouse
    if AH and AH.IsThrottledMessageSystemReady then
        return AH.IsThrottledMessageSystemReady() == true
    end
    return true
end

--- Ask the AH for every auction (a full "replicate" scan); REPLICATE_ITEM_LIST_UPDATE fires
--- when they're readable. The AH answers one per 15 minutes. Verified to work from addon code
--- on Forever, 3 Dec 2026 (docs/spec.md, "AH queries from addon code do work"). Returns false
--- when the client lacks the call.
function Compat.ReplicateItems()
    local AH = C_AuctionHouse
    if not (AH and AH.ReplicateItems) then
        return false
    end
    return (pcall(AH.ReplicateItems))
end

function Compat.NumReplicateItems()
    local AH = C_AuctionHouse
    return AH and AH.GetNumReplicateItems and AH.GetNumReplicateItems() or 0
end

--- Auction `index` (0-based) of the last full scan: { qty, buyout (copper, whole auction;
--- 0 = bid-only), itemId, ready (the client has the item's data), link }, or nil.
function Compat.ReplicateAuction(index)
    local AH = C_AuctionHouse
    if not (AH and AH.GetReplicateItemInfo) then
        return nil
    end
    local ok, _, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, itemId, hasAllInfo =
        pcall(AH.GetReplicateItemInfo, index)
    if not ok or not itemId then
        return nil
    end
    local link = AH.GetReplicateItemLink and AH.GetReplicateItemLink(index)
    return { qty = count or 0, buyout = buyout or 0, itemId = itemId, ready = hasAllInfo == true, link = link }
end

--- Show an item in the open auction window, as if you'd clicked it in the search results.
--- `exact`: the item has no variants (no bonus lists), so its listings open directly
--- (AuctionHouseFrame:SelectBrowseResult, which switches to the item's Buy view and sends the
--- search); `price` is shown until the listings load. Otherwise, or if that fails, the name
--- goes in the Buy tab's search box and is searched, and you pick the row. Returns "shown",
--- "searched", "pending" (the client is loading the item's key info; ITEM_KEY_ITEM_INFO_RECEIVED
--- fires, then call again), or nil (no auction window, or the client refused).
function Compat.ShowInAuctionHouse(itemId, exact, price)
    local f, AH = AuctionHouseFrame, C_AuctionHouse
    if not (f and f:IsShown() and AH and AH.MakeItemKey) then
        return nil
    end
    if exact and f.SelectBrowseResult and AH.GetItemKeyInfo then
        local key = AH.MakeItemKey(itemId)
        if not AH.GetItemKeyInfo(key) then
            return "pending"
        end
        if pcall(f.SelectBrowseResult, f, { itemKey = key, minPrice = price or 0 }) then
            return "shown"
        end
    end
    local name = Compat.ItemName(itemId)
    local bar = f.SearchBar
    if not (name and bar and bar.StartSearch and f.SetSearchText) then
        return nil
    end
    if f.SetDisplayMode and AuctionHouseFrameDisplayMode then
        pcall(f.SetDisplayMode, f, AuctionHouseFrameDisplayMode.Buy) -- the search box is on the Buy tab
    end
    if not f:SetSearchText(name) then
        return nil
    end
    if not pcall(bar.StartSearch, bar) then
        return nil
    end
    return "searched"
end

--- With the auction window open: put a link's item name in the Buy tab's search box (switching
--- to the Buy tab from a Sell one), as AuctionHouseFrame:SetSearchText does for "Show in the AH".
--- Returns "search", or nil (no window, not an item link, or the window refused).
local function auctionSearch(link)
    local f = AuctionHouseFrame
    local itemId = tonumber(string.match(link, "|Hitem:(%d+)"))
    if not (itemId and f and f:IsShown() and f.SetSearchText) then
        return nil
    end
    local name = Compat.ItemName(itemId) or string.match(link, "|h%[(.-)%]|h")
    if not name then
        return nil
    end
    local buy = AuctionHouseFrameDisplayMode and AuctionHouseFrameDisplayMode.Buy
    if buy and f.SetDisplayMode and not (f.GetDisplayMode and f:GetDisplayMode() == buy) then
        pcall(f.SetDisplayMode, f, buy)
    end
    local ok, set = pcall(f.SetSearchText, f, name)
    return ok and set ~= false and "search" or nil
end

--- Put an item link where a shift-click on an item would. Typing in chat: there
--- (ChatFrameUtil.InsertLink, the client's own handler, which also fills the macro editor and
--- the professions search). Else with the auction window open: its search box (11 Dec 2026, the
--- user: a recipe shift-clicked from the step panel didn't reach the AH search; the addon now
--- fills it itself). Else chat opens with the link. Returns "inserted", "search", "chat", or nil.
function Compat.InsertLink(link)
    if type(link) ~= "string" then
        return nil
    end
    local util = ChatFrameUtil
    local chatting = util and util.GetActiveWindow and util.GetActiveWindow()
    local result
    if not chatting then
        result = auctionSearch(link)
    end
    if not result and util and util.InsertLink then
        local ok, taken = pcall(util.InsertLink, link)
        if ok and taken then
            result = "inserted"
        elseif util.OpenChat and pcall(util.OpenChat, link) then
            result = "chat"
        end
    end
    if ns.debug then
        Compat.Print(string.format("|cff9d9d9ddebug:|r link %s: %s (typing in chat: %s, AH open: %s)", link,
            tostring(result), tostring(chatting ~= nil and chatting ~= false),
            tostring(AuctionHouseFrame ~= nil and AuctionHouseFrame:IsShown() == true)))
    end
    return result
end

--- Put an item's link where a shift-click from your bags would (Compat.InsertLink). An item the
--- client hasn't loaded has no link yet: it's asked for, and tried again for a few seconds
--- (11 Dec 2026, the user: shift-clicking a recipe did nothing, while items seen this session
--- worked).
function Compat.InsertItemLink(itemId, tries)
    local link = Compat.ItemLink(itemId)
    if link then
        return Compat.InsertLink(link)
    end
    tries = tries or 15
    if tries > 0 then
        Compat.After(0.2, function() Compat.InsertItemLink(itemId, tries - 1) end)
    end
    return nil
end

--- A spell's chat link (a recipe taught by a trainer), or nil.
function Compat.SpellLink(spellId)
    if C_Spell and C_Spell.GetSpellLink then
        local ok, link = pcall(C_Spell.GetSpellLink, spellId)
        return ok and type(link) == "string" and link or nil
    end
    return nil
end

--- Whether Shift is held (shift-click links an item, as in your bags).
function Compat.ShiftDown()
    return IsShiftKeyDown and IsShiftKeyDown() == true or false
end

--- The game tooltip for a hyperlink ("item:4338:...") beside `owner`, then `lines`.
function Compat.ShowLinkTooltip(owner, link, lines)
    if not GameTooltip then
        return
    end
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    pcall(GameTooltip.SetHyperlink, GameTooltip, link)
    for _, line in ipairs(lines or {}) do
        GameTooltip:AddLine(line, 1, 1, 1, true)
    end
    GameTooltip:Show()
end

--- Whether the auction window is on its Sell tab (an item picked to post), from its display
--- mode (Blizzard_AuctionHouseFrame.lua: CommoditiesSell / ItemSell).
function Compat.AuctionHouseSelling()
    local f, modes = AuctionHouseFrame, AuctionHouseFrameDisplayMode
    if not (f and modes and f.displayMode) then
        return false
    end
    return f.displayMode == modes.CommoditiesSell or f.displayMode == modes.ItemSell
end

--- Whether the item id exists (scans sometimes return auctions of items that don't).
function Compat.ItemExists(itemId)
    if C_Item and C_Item.DoesItemExistByID then
        local ok, exists = pcall(C_Item.DoesItemExistByID, itemId)
        return ok and exists == true
    end
    return true
end

--- Listings the auction window has loaded for a commodity, as { unit, qty, own } rows; your
--- own units in a row are split into a row of their own. Second value: all rows loaded.
--- This only reads; searches come from the window (you press Search).
function Compat.CommodityRows(itemId)
    local AH, rows = C_AuctionHouse, {}
    if not (AH and AH.GetNumCommoditySearchResults and AH.GetCommoditySearchResultInfo) then
        return rows, false
    end
    for i = 1, AH.GetNumCommoditySearchResults(itemId) or 0 do
        local r = AH.GetCommoditySearchResultInfo(itemId, i)
        if r and r.unitPrice and r.quantity then
            local mine = math.min(r.numOwnerItems or 0, r.quantity)
            if r.quantity > mine then
                rows[#rows + 1] = { unit = r.unitPrice, qty = r.quantity - mine }
            end
            if mine > 0 then
                rows[#rows + 1] = { unit = r.unitPrice, qty = mine, own = true }
            end
        end
    end
    local full = AH.HasFullCommoditySearchResults and AH.HasFullCommoditySearchResults(itemId) or false
    return rows, full
end

--- Listings loaded for a non-commodity item key, as { unit, qty, own, whole, link } rows (one
--- per auction; bid-only auctions are left out).
function Compat.ItemRows(itemKey)
    local AH, rows = C_AuctionHouse, {}
    if not (AH and AH.GetNumItemSearchResults and AH.GetItemSearchResultInfo) then
        return rows, false
    end
    for i = 1, AH.GetNumItemSearchResults(itemKey) or 0 do
        local r = AH.GetItemSearchResultInfo(itemKey, i)
        if r and r.buyoutAmount and r.quantity and r.quantity > 0 then
            rows[#rows + 1] = { unit = math.floor(r.buyoutAmount / r.quantity), qty = r.quantity,
                own = r.containsOwnerItem == true, whole = true, link = r.itemLink, auctionId = r.auctionID }
        end
    end
    local full = AH.HasFullItemSearchResults and AH.HasFullItemSearchResults(itemKey) or false
    return rows, full
end

-- The post window's duration choices, in dropdown order: CalculateCommodityDeposit takes the
-- position (Forever offers 8 / 24 / 48 h).
local DURATION_INDEX = { [8] = 1, [24] = 2, [48] = 3 }

--- The real deposit for posting `qty` of a commodity for `hours` (8, 24 or 48), or nil (away
--- from the AH, or the client refused).
function Compat.CommodityDeposit(itemId, qty, hours)
    local AH = C_AuctionHouse
    if not (AH and AH.CalculateCommodityDeposit and DURATION_INDEX[hours]) then
        return nil
    end
    local ok, deposit = pcall(AH.CalculateCommodityDeposit, itemId, DURATION_INDEX[hours], qty)
    return ok and deposit or nil
end

--- The commodity purchase the window's buy dialog is confirming: itemID, quantity (read
--- only; the dialog stores them in SetItemID). nil when there is none.
function Compat.CommodityPurchase()
    local dialog = AuctionHouseFrame and AuctionHouseFrame.BuyDialog
    if not dialog then
        return nil
    end
    return dialog.itemID, dialog.quantity
end

-- The last menu opened for a button (`below`): owner, frame, whether it was open as of the last
-- frame, and whether it was open as the owner's current press began. The game closes an open
-- menu on any press outside it before the button's OnMouseDown runs, so the press reads the
-- last frame's state, kept by an OnUpdate while the menu is open. (Hooking the menu's OnHide
-- worked once only, 7 Dec 2026: the game reuses menu frames, likely resetting their scripts.)
local buttonMenu = {}
local hookedOwners = {}
local watcher

local function buttonMenuShown()
    return buttonMenu.menu ~= nil and buttonMenu.menu:IsShown()
end

local function watchButtonMenu()
    watcher = watcher or CreateFrame("Frame")
    buttonMenu.shownLastFrame = true
    watcher:SetScript("OnUpdate", function(self)
        buttonMenu.shownLastFrame = buttonMenuShown()
        if not buttonMenu.shownLastFrame then
            self:SetScript("OnUpdate", nil)
        end
    end)
end

local function closeMenu(menu)
    local manager = Menu and Menu.GetManager and Menu.GetManager()
    if manager and manager.CloseMenus then
        manager:CloseMenus()
    elseif menu.Close then
        menu:Close()
    else
        menu:Hide()
    end
end

--- Open a dropdown menu at `owner` (Blizzard's MenuUtil, 11.0+). items: { text, onClick,
--- enabled (false greys it out), radio (a radio button, the game's own dot; `selected` fills it) }
--- or { divider = true }. `below` makes it a button's menu: under `owner`, left edges aligned,
--- instead of at the cursor, and a click on `owner` while it's open closes it. Returns false
--- when the client has no MenuUtil.
function Compat.ContextMenu(owner, items, below)
    if not (MenuUtil and MenuUtil.CreateContextMenu) then
        return false
    end
    if below and buttonMenu.owner == owner and (buttonMenu.openAtPress or buttonMenuShown()) then
        buttonMenu.openAtPress = false
        if buttonMenuShown() then
            closeMenu(buttonMenu.menu)
        end
        return true
    end
    local menu = MenuUtil.CreateContextMenu(owner, function(_, root)
        for _, item in ipairs(items) do
            if item.divider then
                root:CreateDivider()
            elseif item.radio and root.CreateRadio then
                local selected = item.selected
                root:CreateRadio(item.text, function() return selected end, function() item.onClick() end)
            else
                local b = root:CreateButton(item.text, item.onClick)
                if item.enabled == false then
                    b:SetEnabled(false)
                end
            end
        end
    end)
    buttonMenu = {}
    if not (below and menu and menu.ClearAllPoints) then
        return true
    end
    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", 0, -2)
    buttonMenu = { owner = owner, menu = menu }
    watchButtonMenu()
    if not hookedOwners[owner] then
        hookedOwners[owner] = true
        owner:HookScript("OnMouseDown", function(self)
            buttonMenu.openAtPress = buttonMenu.owner == self
                and (buttonMenuShown() or buttonMenu.shownLastFrame == true)
        end)
    end
    return true
end

--- A tooltip line that is a small gap between sections (Compat.ShowTooltip).
Compat.TOOLTIP_GAP = { gap = true }

local GAP_FONT_SIZE = 4 -- a blank line in this size: a gap smaller than a line of text
local shrunk = {} -- tooltip lines shrunk into gaps, with their font to put back
local gapHooked = false

--- Give the tooltip's lines shrunk into gaps their fonts back (the lines are reused by every
--- tooltip after ours).
local function restoreGaps()
    for fs, font in pairs(shrunk) do
        fs:SetFont(font[1], font[2], font[3])
    end
    shrunk = {}
end

--- Add a gap: a blank line whose font is shrunk (a plain blank line was too much space; the
--- user, 13 Dec 2026). Restored when the tooltip is cleared or hidden.
local function addGap()
    GameTooltip:AddLine(" ")
    if not gapHooked and GameTooltip.HookScript then
        gapHooked = true
        GameTooltip:HookScript("OnHide", restoreGaps)
        pcall(GameTooltip.HookScript, GameTooltip, "OnTooltipCleared", restoreGaps)
    end
    local n = GameTooltip.NumLines and GameTooltip:NumLines()
    local fs = n and GameTooltip.GetName and _G[GameTooltip:GetName() .. "TextLeft" .. n]
    if fs and fs.GetFont and not shrunk[fs] then
        local path, size, flags = fs:GetFont()
        if path then
            shrunk[fs] = { path, size, flags }
            fs:SetFont(path, GAP_FONT_SIZE, flags)
        end
    end
end

--- Show the game tooltip beside `owner`: the item's own tooltip when `itemId` is given (and
--- the client can show it), then `lines`: strings (already colored), { left, right } for a
--- two-column row (a gray label, its value in white on the right), or Compat.TOOLTIP_GAP.
function Compat.ShowTooltip(owner, itemId, lines)
    if not GameTooltip then
        return
    end
    restoreGaps()
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    local shown = itemId and GameTooltip.SetItemByID and pcall(GameTooltip.SetItemByID, GameTooltip, itemId)
    for i, line in ipairs(lines) do
        if i == 1 and not shown and type(line) ~= "table" then
            -- Wrapped like the lines under it: a tooltip is as wide as its widest unwrapped line,
            -- and a long step title made some tooltips span half the screen (the user, 13 Dec 2026).
            GameTooltip:SetText(line, 1, 1, 1, 1, true)
        elseif line == Compat.TOOLTIP_GAP then
            addGap()
        else
            if i == 1 and shown then
                addGap()
            end
            if type(line) == "table" then
                GameTooltip:AddDoubleLine(line[1], line[2], 0.62, 0.62, 0.62, 1, 1, 1)
            else
                GameTooltip:AddLine(line, 1, 1, 1, true)
            end
        end
    end
    GameTooltip:Show()
end

function Compat.HideTooltip()
    if GameTooltip then
        GameTooltip:Hide()
    end
end

--- The auction window's frame once Blizzard_AuctionHouseUI has loaded, else nil.
function Compat.AuctionHouseFrame()
    return AuctionHouseFrame
end

--- The bank window while it shows, else nil (a bag addon may show its own in its place).
function Compat.BankFrame()
    return BankFrame and BankFrame:IsShown() and BankFrame or nil
end

--- Whether you're fighting, and whether you're in a dungeon, raid or battleground.
function Compat.InCombat()
    return UnitAffectingCombat ~= nil and UnitAffectingCombat("player") == true
end

function Compat.InInstance()
    return IsInInstance ~= nil and (IsInInstance()) == true
end

--- Reload the UI (/reload): the only way to load a newer data file. Addons can't reach the
--- network or start programs, so the sync on your computer writes the file and this loads it.
function Compat.ReloadUI()
    if C_UI and C_UI.Reload then
        C_UI.Reload()
    elseif ReloadUI then
        ReloadUI()
    end
end

--- The cursor's position in UIParent's coordinates.
function Compat.CursorPosition()
    local x, y = GetCursorPosition()
    local scale = UIParent:GetEffectiveScale()
    return x / scale, y / scale
end

--- Run fn after `seconds`.
function Compat.After(seconds, fn)
    if C_Timer and C_Timer.After then
        C_Timer.After(seconds, fn)
    else
        fn()
    end
end

--- Say `msg` in chat, unless the Settings tab's "Hide all chat messages" is on (`always`: the
--- reply to changing that setting; with /fahp debug on, everything shows).
function Compat.Print(msg, always)
    if not always and not ns.debug and ns.SilentChat and ns.SilentChat() then
        return
    end
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99Forever AH Planner|r: " .. tostring(msg))
end

--- The quest tracker's fonts, by name: its lines' and its headers' (Blizzard_ObjectiveTracker).
--- Text in them follows the tracker's text size (Edit Mode). Else the closest common ones.
function Compat.TrackerFonts()
    return ObjectiveTrackerLineFont and "ObjectiveTrackerLineFont" or "GameFontHighlight",
        ObjectiveTrackerHeaderFont and "ObjectiveTrackerHeaderFont" or "GameFontNormalMed2"
end

-- Location ------------------------------------------------------------------------------------

--- `v`, or nil when it's one of the client's secret values (some unit values are opaque to
--- addons on Forever: they can't be compared or stored usefully).
local function plain(v)
    if issecretvalue and issecretvalue(v) then
        return nil
    end
    return v
end
Compat.Plain = plain

--- Where you stand: { map (uiMapID), x, y (0-1 on that map), name (the map's), sub (the
--- subzone: "Booty Bay" in Stranglethorn Vale) }, or nil (in an instance, on a loading screen,
--- or a client without C_Map).
function Compat.PlayerPosition()
    if not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetPlayerMapPosition) then
        return nil
    end
    local map = C_Map.GetBestMapForUnit("player")
    local pos = map and C_Map.GetPlayerMapPosition(map, "player")
    if not pos then
        return nil
    end
    local x, y = pos:GetXY()
    x, y = tonumber(plain(x)), tonumber(plain(y))
    if not x or not y or (x == 0 and y == 0) then
        return nil
    end
    local info = C_Map.GetMapInfo and C_Map.GetMapInfo(map)
    local sub = GetSubZoneText and plain(GetSubZoneText()) or nil
    return { map = map, x = x, y = y, name = info and info.name or nil, sub = sub ~= "" and sub or nil }
end

--- A zone's map id from its name ("Tanaris" -> 1446), from the client's map list (every map
--- under Azeroth, else under the two continents), built once. Zones win over other maps of the
--- same name. Nil when not found. Recipe sources name an NPC's zone only, so a trip to one you
--- haven't recorded is timed to the zone's middle (11 Dec 2026).
local zoneIndex
function Compat.ZoneMapId(name)
    if not (name and C_Map and C_Map.GetMapChildrenInfo) then
        return nil
    end
    if not zoneIndex then
        zoneIndex = {}
        local kinds = {}
        for _, root in ipairs({ 947, 1414, 1415 }) do -- Azeroth; Kalimdor, Eastern Kingdoms
            local ok, list = pcall(C_Map.GetMapChildrenInfo, root, nil, true)
            for _, m in ipairs(ok and type(list) == "table" and list or {}) do
                local n = plain(m.name)
                if type(n) == "string" and m.mapID and (not zoneIndex[n] or (m.mapType == 3 and kinds[n] ~= 3)) then
                    zoneIndex[n], kinds[n] = m.mapID, m.mapType
                end
            end
        end
    end
    return zoneIndex[name]
end

--- The NPC you're talking to (a merchant, trainer, auctioneer), or nil (none, or its name is a
--- secret value).
function Compat.NpcName()
    if not (UnitExists and plain(UnitExists("npc"))) then
        return nil
    end
    local name = plain((UnitName("npc")))
    return type(name) == "string" and name ~= "" and name or nil
end

--- What the open merchant sells: { [itemId] = copper per unit }, or nil without a merchant.
function Compat.MerchantItems()
    if not (GetMerchantNumItems and GetMerchantItemID) then
        return nil
    end
    local items = {}
    for i = 1, plain(GetMerchantNumItems()) or 0 do
        local id = plain(GetMerchantItemID(i))
        if type(id) == "number" then
            local price, stack
            if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
                local info = C_MerchantFrame.GetItemInfo(i)
                price, stack = info and info.price, info and info.stackCount
            elseif GetMerchantItemInfo then
                local _
                _, _, price, stack = GetMerchantItemInfo(i)
            end
            price, stack = plain(price), plain(stack)
            items[id] = math.floor((tonumber(price) or 0) / math.max(tonumber(stack) or 1, 1))
        end
    end
    return items
end

Compat.TRAVEL_ADDON = "ShortestPathForever"
Compat.TRAVEL_URL = "https://www.curseforge.com/wow/addons/shortest-path-forever"

--- Shortest Path Forever's API (an optional dependency: travel times), when a version we know
--- (1 or 2) is loaded; else nil. Its code and data stay its own (GPL): we only call it.
local function travelApi()
    local spf = ShortestPathForever
    local api = type(spf) == "table" and spf.API
    if type(api) == "table" and (api.version == 1 or api.version == 2) and type(api.Estimate) == "function" then
        return api
    end
    return nil
end

--- Whether Shortest Path Forever can give travel times, and its version ("1.54.2") when loaded.
function Compat.TravelAvailable()
    if not travelApi() then
        return false
    end
    local version = C_AddOns and C_AddOns.GetAddOnMetadata
        and C_AddOns.GetAddOnMetadata(Compat.TRAVEL_ADDON, "Version")
    return true, version
end

--- Seconds to travel from `from` ({ map, x, y }; nil: where you stand, counting your hearthstone
--- and portals) to `to`, by Shortest Path Forever. Nil and why when it can't say: "missing" (not
--- installed), "combat", "loading" (try again), "unreachable", "invalid", "unavailable" (you're
--- in an instance or on a taxi), "error".
function Compat.TravelSeconds(from, to)
    local api = travelApi()
    if not api then
        return nil, "missing"
    end
    local ok, seconds, why
    if from then
        ok, seconds, why = pcall(api.Estimate, from.map, from.x, from.y, to.map, to.x, to.y)
    else
        ok, seconds, why = pcall(api.Estimate, "player", nil, nil, to.map, to.x, to.y)
    end
    if not ok then
        return nil, "error"
    end
    if type(seconds) ~= "number" then
        return nil, why or "unreachable"
    end
    return seconds
end

return Compat
