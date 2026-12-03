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

--- Listings the auction window has loaded for a commodity, as { unit, qty, own } rows; your
--- own units in a row are split into a row of their own. Second value: all rows loaded.
--- Reading results is allowed from addon code; starting a search is not (docs/spec.md, "AH
--- queries"), so this never queries.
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

--- Open a dropdown menu at `owner` (Blizzard's MenuUtil, 11.0+). items: { text, onClick,
--- enabled (false greys it out) } or { divider = true }. Returns false when the client has no
--- MenuUtil.
function Compat.ContextMenu(owner, items)
    if not (MenuUtil and MenuUtil.CreateContextMenu) then
        return false
    end
    MenuUtil.CreateContextMenu(owner, function(_, root)
        for _, item in ipairs(items) do
            if item.divider then
                root:CreateDivider()
            else
                local b = root:CreateButton(item.text, item.onClick)
                if item.enabled == false then
                    b:SetEnabled(false)
                end
            end
        end
    end)
    return true
end

--- Show the game tooltip beside `owner`: the item's own tooltip when `itemId` is given (and
--- the client can show it), then `lines` (strings, already colored).
function Compat.ShowTooltip(owner, itemId, lines)
    if not GameTooltip then
        return
    end
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    local shown = itemId and GameTooltip.SetItemByID and pcall(GameTooltip.SetItemByID, GameTooltip, itemId)
    for i, line in ipairs(lines) do
        if i == 1 and not shown then
            GameTooltip:SetText(line)
        else
            if i == 1 then
                GameTooltip:AddLine(" ")
            end
            GameTooltip:AddLine(line, 1, 1, 1, true)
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

function Compat.Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99Forever AH Planner|r: " .. tostring(msg))
end

return Compat
