-- Smoke test for the WoW-facing files (Compat, Core, UI): loads the whole addon in .toc order
-- against stubbed WoW globals, fires the login events and runs the slash commands. It catches
-- runtime errors (nil fields, typos) offline; layout and real API behavior still need the game.
-- luacheck: globals CreateFrame UIParent UISpecialFrames DEFAULT_CHAT_FRAME UnitFactionGroup UnitName UnitLevel
-- luacheck: globals GetRealmName GetServerTime GetMoney C_GameRules C_Item C_Timer Enum SlashCmdList
-- luacheck: globals ForeverAHPlannerDB SLASH_FOREVERAHPLANNER1 UnitExists C_AuctionHouse AuctionHouseFrame MenuUtil
-- luacheck: globals GameTooltip C_UI Minimap GetCursorPosition AuctionHouseFrameDisplayMode ChatFrameUtil
-- luacheck: globals IsShiftKeyDown C_Container C_TradeSkillUI C_Spell GetInboxNumItems GetInboxHeaderInfo GetInboxItem
-- luacheck: globals EventRegistry ProfessionsFrame ProfessionsFrame_LoadUI UnitAffectingCombat
-- luacheck: globals GetInboxItemLink GetProfessions GetProfessionInfo GetTime IsLoggedIn IsPlayerSpell
-- luacheck: globals GetNumTrainerServices GetTrainerServiceInfo GetTrainerServiceCost GetTrainerServiceSkillReq
-- luacheck: globals GetTrainerServiceTypeFilter GetTrainerServiceStepIndex IsTradeskillTrainer debugprofilestop
-- luacheck: globals C_Map C_AddOns ShortestPathForever GetMerchantNumItems GetMerchantItemID GetMerchantItemInfo
-- luacheck: globals GetSubZoneText BankFrame IsInInstance

return function(t)
    local function readToc()
        local files = {}
        for line in io.lines("ForeverAHPlanner.toc") do
            local path = line:match("^([%w_\\]+%.lua)%s*$")
            if path and not path:match("^Data") then
                files[#files + 1] = (path:gsub("\\", "/"))
            end
        end
        return files
    end

    --- Minimal frame stub: remembers scripts, events, text and shown state; other methods no-op.
    local frames = {}
    local function stub(kind)
        local o = { kind = kind, scripts = {}, events = {}, shown = true, enabled = true }
        frames[#frames + 1] = o
        local methods = {
            SetScript = function(self, name, fn) self.scripts[name] = fn end,
            HookScript = function(self, name, fn)
                local before = self.scripts[name]
                self.scripts[name] = before and function(...) before(...) fn(...) end or fn
            end,
            RegisterEvent = function(self, e) self.events[e] = true end,
            UnregisterEvent = function(self, e) self.events[e] = nil end,
            Show = function(self)
                self.shown = true
                if self.scripts.OnShow then self.scripts.OnShow(self) end
            end,
            Hide = function(self)
                self.shown = false
                if self.scripts.OnHide then self.scripts.OnHide(self) end
            end,
            IsShown = function(self) return self.shown end,
            SetText = function(self, text) self.text = text end,
            GetText = function(self) return self.text end,
            GetStringHeight = function() return 120 end,
            Enable = function(self) self.enabled = true end,
            -- Edit boxes: focus as the game does it; losing it runs OnEditFocusLost.
            SetFocus = function(self) self.focused = true end,
            HasFocus = function(self) return self.focused == true end,
            ClearFocus = function(self)
                if self.focused then
                    self.focused = false
                    if self.scripts.OnEditFocusLost then self.scripts.OnEditFocusLost(self) end
                end
            end,
            Disable = function(self) self.enabled = false end,
            SetEnabled = function(self, on) self.enabled = on and true or false end,
            LockHighlight = function(self) self.locked = true end,
            UnlockHighlight = function(self) self.locked = false end,
            SetChecked = function(self, on) self.checked = on and true or false end,
            GetChecked = function(self) return self.checked == true end,
            CreateFontString = function(self)
                local fs = stub("FontString")
                fs.parent, fs.text = self, ""
                return fs
            end,
            CreateTexture = function() return stub("Texture") end,
            CreateAnimationGroup = function()
                local group = stub("AnimationGroup")
                rawset(group, "Play", function(self) self.plays = (rawget(self, "plays") or 0) + 1 end)
                return group
            end,
            CreateAnimation = function() return stub("Animation") end,
            SetAlpha = function(self, a) self.alpha = a end,
            SetColorTexture = function(self, r, g, b, a) self.color = { r, g, b, a } end,
        }
        return setmetatable(o, { __index = function(_, k) return methods[k] or function() end end })
    end

    --- Core's event frame: the one listening for PLAYER_LOGIN.
    local function eventFrame()
        for _, f in ipairs(frames) do
            if f.events.PLAYER_LOGIN then
                return f
            end
        end
    end

    -- What the stubbed client shows: bag counts, the auctioneer's faction, loaded listings.
    local world

    --- opts.noTravel: Shortest Path Forever isn't installed. opts.lateLoad: the addon is loaded
    --- once you're already in the world (no PLAYER_LOGIN).
    local function setup(money, opts)
        opts = opts or {}
        frames = {}
        local chat = {}
        world = { bags = {}, npc = nil, results = {}, replicate = {}, loaded = {},
            -- Detection (2c): container slots per bag id ({ itemID, stackCount, isBound,
            -- hyperlink }), the mailbox ({ money, cod, items = { { id, count } } }), professions,
            -- the open profession window and recipe cooldowns (seconds left).
            containers = {}, inbox = {}, professions = {}, trade = nil, recipeCooldowns = {}, spellCooldowns = {} }
        CreateFrame = function(kind, name, parent, template)
            local f = stub(kind)
            f.name, f.parent, f.template = name, parent, template
            return f
        end
        UIParent, UISpecialFrames = stub("UIParent"), {}
        UIParent.GetEffectiveScale = function() return 1 end
        DEFAULT_CHAT_FRAME = { AddMessage = function(_, msg) chat[#chat + 1] = msg end }
        UnitFactionGroup = function(unit)
            if unit == "npc" then
                return world.npc ~= "goblin" and world.npc or nil
            end
            return "Alliance"
        end
        UnitExists = function(unit) return unit == "npc" and world.npc ~= nil end
        UnitName = function(unit) return unit == "npc" and world.npcName or "Tester" end
        UnitLevel = function() return world.level or 60 end
        GetRealmName = function() return "" end
        GetServerTime = function() return FAHP_Data.generatedAt + 600 end
        GetMoney = function() return money end
        Enum = { GameRule = { HardcoreRuleset = 10, RPRuleset = 214, PvPRuleset = 213 },
            BagIndex = { Backpack = 0, ReagentBag = 5, CharacterBankTab_1 = 6, CharacterBankTab_2 = 7,
                AccountBankTab_1 = 15 } }
        C_Container = {
            GetContainerNumSlots = function(bag)
                local c = world.containers[bag]
                return c and 16 or 0
            end,
            GetContainerItemInfo = function(bag, slot)
                local c = world.containers[bag]
                return c and c[slot]
            end,
        }
        GetInboxNumItems = function() return #world.inbox, #world.inbox end
        GetInboxHeaderInfo = function(i)
            local m = world.inbox[i]
            return nil, nil, "Auction House", "Won", m.money or 0, m.cod or 0, 30, #(m.items or {})
        end
        GetInboxItem = function(i, a)
            local it = world.inbox[i].items and world.inbox[i].items[a]
            if it then
                return "name", it[1], 0, it[2], 1, true, false
            end
        end
        GetProfessions = function()
            local p = world.professions.indices or {}
            return p[1], p[2], p[3], p[4], p[5]
        end
        GetProfessionInfo = function(index)
            local p = world.professions[index]
            return p[1], 0, p[2], p[3], 0, 0, p[4]
        end
        C_TradeSkillUI = {
            GetBaseProfessionInfo = function()
                local w = world.trade
                return w and { professionID = w.skillLine, professionName = w.name, skillLevel = w.rank,
                    maxSkillLevel = w.max }
            end,
            IsTradeSkillLinked = function() return world.trade and world.trade.linked == true end,
            GetAllRecipeIDs = function()
                local ids = {}
                for id in pairs(world.trade.recipes) do
                    ids[#ids + 1] = id
                end
                return ids
            end,
            GetRecipeInfo = function(id) return { recipeID = id, learned = world.trade.recipes[id] == true } end,
            GetRecipeCooldown = function(id) return world.recipeCooldowns[id] end,
            IsRecipeProfessionLearned = function() return not world.professionMissing end,
            OpenRecipe = function(id) world.openedRecipe = id end,
        }
        C_Spell = { GetSpellName = function(id) return id == 17187 and "Transmute: Arcanite" or nil end,
            -- Seconds left per spell id: world.spellCooldowns, else what the profession window
            -- says (the game reports one cooldown both ways); none: ready.
            GetSpellCooldown = function(id)
                local left = world.spellCooldowns[id] or world.recipeCooldowns[id]
                return left and { startTime = 500, duration = left, isEnabled = true, modRate = 1 }
                    or { startTime = 0, duration = 0, isEnabled = true, modRate = 1 }
            end }
        GetTime = function() return 500 end
        IsLoggedIn = function() return opts.lateLoad == true end
        IsPlayerSpell = nil -- a test sets it to read known recipes without the profession window
        C_GameRules = { IsGameRuleActive = function() return false end } -- Normal ruleset
        C_Item = {
            GetItemNameByID = function(id) return id == 4338 and "Mageweave Cloth" or nil end,
            RequestLoadItemDataByID = function(id) world.loaded[id] = true end,
            GetItemInfo = function(id)
                if id == 4338 then
                    return "Mageweave Cloth", "|cffffffff|Hitem:4338::::::::60:::::::::|h[Mageweave Cloth]|h|r"
                end
            end,
            -- With includeBank: plus the bank tabs' units (containers 6-14), open or not, as
            -- the game counts them.
            GetItemCount = function(id, includeBank)
                local n = world.bags[id] or 0
                for bag = 6, includeBank and 14 or 0 do
                    for _, slot in ipairs(world.containers[bag] or {}) do
                        n = n + (slot.itemID == id and slot.stackCount or 0)
                    end
                end
                return n
            end,
            DoesItemExistByID = function(id) return id ~= 404 end,
            -- Item classes: 4338 Mageweave and 2589 Linen are trade goods (7), 15226 a green (4).
            GetItemInfoInstant = function(id)
                local class = ({ [15226] = 4, [12360] = 7, [12359] = 7, [12363] = 7 })[id] or 7
                return id, "", "", "", 0, class, 0
            end,
        }
        C_AuctionHouse = {
            GetNumCommoditySearchResults = function(id) return #(world.results[id] or {}) end,
            GetCommoditySearchResultInfo = function(id, i) return world.results[id][i] end,
            HasFullCommoditySearchResults = function() return true end,
            CalculateCommodityDeposit = function(_, duration, qty) return duration == 2 and 50 * qty or nil end,
            -- The addon doesn't search for you (yet): you press Search in the window.
            SendSearchQuery = function() error("addon code sent an AH search") end,
            SendBrowseQuery = function() error("addon code sent an AH browse query") end,
            -- Full scans: world.replicate rows are { itemId, qty, buyout, link, slow } (slow: the
            -- client loads the item's data only after it is asked for it).
            IsThrottledMessageSystemReady = function() return not world.throttled end,
            MakeItemKey = function(id) return { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } end,
            -- Key info the client hasn't loaded yet comes back nil (world.keyInfoMissing).
            GetItemKeyInfo = function(key)
                if world.keyInfoMissing then
                    return nil
                end
                return { itemID = key.itemID, isCommodity = true }
            end,
            ReplicateItems = function() world.scans = (world.scans or 0) + 1 end,
            GetNumReplicateItems = function() return #world.replicate end,
            GetReplicateItemInfo = function(i)
                local r = world.replicate[i + 1]
                local ready = not r.slow or world.loaded[r.itemId] == true
                return "name", 1, r.qty, 1, true, 1, "", 0, 0, r.buyout, 0, nil, nil, "Seller", "Seller", 0, r.itemId,
                    ready
            end,
            GetReplicateItemLink = function(i)
                local r = world.replicate[i + 1]
                if r.slow and not world.loaded[r.itemId] then
                    return nil
                end
                return r.link
            end,
        }
        AuctionHouseFrame = stub("AuctionHouseFrame")
        -- What the window was asked to show: { browse = itemKey } or { search = text }.
        AuctionHouseFrame.SelectBrowseResult = function(_, result) world.shown = { browse = result.itemKey } end
        AuctionHouseFrame.SetSearchText = function(_, text)
            world.searchText = text
            return true
        end
        AuctionHouseFrame.SearchBar = { StartSearch = function() world.shown = { search = world.searchText } end }
        AuctionHouseFrameDisplayMode = { Buy = 1, CommoditiesSell = 2, ItemSell = 3 }
        GameTooltip = {
            SetOwner = function(self) self.lines, self.item = {}, nil end,
            SetItemByID = function(self, id) self.item = id end,
            SetText = function(self, text, _, _, _, _, wrap)
                self.lines[#self.lines + 1] = text
                self.titleWraps = wrap
            end,
            SetHyperlink = function(self, link) self.link = link end,
            AddLine = function(self, text) self.lines[#self.lines + 1] = text end,
            AddDoubleLine = function(self, left, right) self.lines[#self.lines + 1] = left .. " | " .. right end,
            GetName = function() return "GameTooltip" end,
            NumLines = function(self) return #self.lines end,
            HookScript = function(self, script, fn) self.hooks[script] = fn end,
            hooks = {},
            Show = function(self) self.shown = true end,
            Hide = function(self) self.shown = false end,
        }
        -- Blizzard's menus: record the entries of the last menu opened.
        MenuUtil = {
            CreateContextMenu = function(owner, generate)
                local root = { entries = {}, owner = owner }
                function root.CreateButton(_, text, onClick)
                    local e = { text = text, onClick = onClick, enabled = true }
                    function e.SetEnabled(_, on) e.enabled = on end
                    root.entries[#root.entries + 1] = e
                    return e
                end
                function root.CreateRadio(_, text, isSelected, setSelected)
                    local e = { text = text, onClick = setSelected, enabled = true, radio = true, isSelected = isSelected }
                    root.entries[#root.entries + 1] = e
                    return e
                end
                function root.CreateDivider() end
                generate(owner, root)
                world.menu = root
                local menu = { shown = true }
                function menu.ClearAllPoints() root.anchor = nil end
                function menu.SetPoint(_, point, relativeTo, relativePoint)
                    root.anchor = { point, relativeTo, relativePoint }
                end
                function menu.IsShown(self) return self.shown end
                function menu.Hide(self) self.shown = false end
                root.frame = menu
                return menu
            end,
        }
        C_Timer = { After = function(_, fn) fn() end }
        -- A clock that stands still: a plan build never runs past its slice by taking long on a
        -- busy machine, which left builds waiting on queued timers in tests that queue them (a
        -- flaky "a Later heading" failure, 7 Dec 2026). The slicing test forces slices itself.
        debugprofilestop = function() return 0 end
        C_UI = { Reload = function() world.reloaded = true end }
        -- Location-aware planning: world.pos = { map, x, y } where you stand (nil: unknown, so
        -- nothing is recorded), world.mapNames[map]; Shortest Path Forever (unless
        -- opts.noTravel) answers world.seconds(fromMap, fromX, fromY, toMap, toX, toY), else 300.
        C_Map = {
            GetBestMapForUnit = function() return world.pos and world.pos.map end,
            GetPlayerMapPosition = function()
                return world.pos and { GetXY = function() return world.pos.x, world.pos.y end }
            end,
            GetMapInfo = function(map) return { name = world.mapNames and world.mapNames[map] or ("Map " .. map) } end,
        }
        -- An open merchant: world.merchant = { { itemId, price, stack } }; world.subzone.
        GetMerchantNumItems = function() return world.merchant and #world.merchant or 0 end
        GetMerchantItemID = function(i) return world.merchant and world.merchant[i] and world.merchant[i][1] end
        GetMerchantItemInfo = function(i)
            local m = world.merchant and world.merchant[i]
            if m then
                return "item", 134400, m[2], m[3] or 1, -1, true, true, false
            end
        end
        GetSubZoneText = function() return world.subzone or "" end
        C_AddOns = { GetAddOnMetadata = function(_, field) return field == "Version" and "1.54.2" or nil end }
        ShortestPathForever = not opts.noTravel and { API = { version = 2, minor = 16, Estimate = function(...)
            world.estimates = (world.estimates or 0) + 1
            if world.seconds then
                return world.seconds(...)
            end
            return 300
        end } } or nil
        -- The open trainer (2d part 2): world.trainer = { tradeskill, filters = { [type] = shown },
        -- services = { { name, type, cost, skill, level } }, step = index }.
        local function service(i)
            return world.trainer and world.trainer.services[i]
        end
        GetNumTrainerServices = function() return world.trainer and #world.trainer.services or 0 end
        GetTrainerServiceInfo = function(i)
            local sv = service(i)
            if sv then
                return sv.name, sv.type, 134400, sv.charLevel or 0, sv.subtext or "", ""
            end
        end
        GetTrainerServiceCost = function(i) return service(i) and service(i).cost or 0, false end
        GetTrainerServiceSkillReq = function(i)
            local sv = service(i)
            if sv and sv.skill then
                return sv.skill, sv.level, true
            end
        end
        GetTrainerServiceTypeFilter = function(f) return world.trainer and world.trainer.filters[f] or false end
        GetTrainerServiceStepIndex = function() return world.trainer and world.trainer.step or nil end
        IsTradeskillTrainer = function() return world.trainer ~= nil and world.trainer.tradeskill end
        -- The client's link handler: world.typing = a box has focus (it takes the link), else
        -- chat opens with it.
        ChatFrameUtil = {
            InsertLink = function(text)
                if world.typing then
                    world.inserted = text
                    return true
                end
                return false
            end,
            OpenChat = function(text) world.chatOpened = text end,
            -- The chat box you're typing in (world.typing), or nil.
            GetActiveWindow = function() return world.typing and {} or nil end,
        }
        IsShiftKeyDown = function() return world.shift == true end
        Minimap = stub("Minimap")
        Minimap.GetCenter = function() return 100, 100 end
        Minimap.GetWidth = function() return 140 end
        GetCursorPosition = function() return world.cursorX or 0, world.cursorY or 0 end
        SlashCmdList = {}
        ForeverAHPlannerDB = nil
        FAHP_Data = nil
        dofile("tests/fixtures/ForeverAHData.lua")
        local ns = {}
        for _, path in ipairs(readToc()) do
            t.loadAddonFile(path, ns)
        end
        local events = eventFrame()
        events.scripts.OnEvent(events, "ADDON_LOADED", "ForeverAHPlanner")
        if not opts.lateLoad then -- loaded after login: PLAYER_LOGIN has already fired
            events.scripts.OnEvent(events, "PLAYER_LOGIN")
        end
        return ns, chat
    end

    --- Text without color codes (action words are colored; links keep their |H...|h part).
    local function plain(text)
        text = text:gsub("|TInterface\\MoneyFrame\\UI%-GoldIcon[^|]*|t", "g")
            :gsub("|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t", "s")
            :gsub("|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t", "c") -- coin icons read as letters
        return (text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
    end

    local function find(kind, predicate)
        for _, f in ipairs(frames) do
            if f.kind == kind and predicate(f) then
                return f
            end
        end
    end

    --- The frame listening for an event, and a way to fire it.
    local function fire(event, ...)
        for _, f in ipairs(frames) do
            if f.events[event] then
                f.scripts.OnEvent(f, event, ...)
            end
        end
    end

    local function click(label)
        local b = find("Button", function(f) return f.text == label end)
        b.scripts.OnClick(b)
    end

    --- A Philosopher's Stone in a bag (soulbound, so never for sale): Transmute: Arcanite's tool.
    local function holdStone()
        world.containers[3] = { { itemID = 9149, stackCount = 1, isBound = true,
            hyperlink = "|cffffffff|Hitem:9149::::::::60:::::::::|h[x]|h|r" } }
        world.bags[9149] = 1
        fire("BAG_UPDATE_DELAYED")
    end

    --- The plan window's Settings tab: a gear icon, no label.
    local function clickSettings()
        local b = find("Button", function(f) return rawget(f, "isSettingsTab") == true end)
        b.scripts.OnClick(b)
    end


    --- Click the step panel's menu button (an icon in its header).
    local function openMenu()
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        panel.menu.scripts.OnClick(panel.menu)
    end

    --- Open the step panel's menu and pick the entry starting with `label`; returns the entry.
    local function menu(label)
        openMenu()
        for _, e in ipairs(world.menu.entries) do
            if e.text:sub(1, #label) == label then
                if e.enabled then
                    e.onClick()
                end
                return e
            end
        end
        error("no menu entry " .. label)
    end

    --- What shows on the step panel (its font strings, colors stripped) but the rows of the next
    --- steps: the current step, the other open one, the replan bar.
    local function panelText()
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        local parts = {}
        for _, f in ipairs(frames) do
            -- On the panel, or inside it (bars, the message lines' scroll frame).
            local inside, p = false, rawget(f, "parent")
            while p and p.shown and not rawget(p, "isNextRow") and not inside do
                inside = p == panel
                p = rawget(p, "parent")
            end
            if f.kind == "FontString" and f.shown and f.text ~= "" and inside then
                parts[#parts + 1] = plain(f.text)
            end
        end
        -- Each open step's facts as "label value", then its lines, in the order they're drawn (their
        -- font strings are made as needed, so not in that order above).
        for _, card in ipairs({ panel.current, panel.other }) do
            if card.shown and rawget(panel, "shown") then
                for _, fact in ipairs(card.facts) do
                    parts[#parts + 1] = plain(fact.label.text .. " " .. fact.value.text)
                end
                for _, line in ipairs(card.lines) do
                    parts[#parts + 1] = plain(line.text)
                end
            end
        end
        return table.concat(parts, "\n")
    end

    --- The rows under the panel's current step, as { "3 Buy 23 x Mageweave Cloth 2g 33s", ... }.
    local function nextRows()
        local list = {}
        for _, f in ipairs(frames) do
            if rawget(f, "isNextRow") and f.shown then
                list[#list + 1] = plain(f.number.text .. " " .. f.title.text
                    .. (f.value.text ~= "" and (" " .. f.value.text) or ""))
            end
        end
        return list
    end

    --- Click step `index`'s row under the current step, or with `label` pick that entry of its
    --- right-click menu.
    local function clickRow(index, label)
        local row = find("Button", function(f) return rawget(f, "isNextRow") and f.shown and f.step.index == index end)
        assert(row, "no row for step " .. index)
        row.scripts.OnClick(row, label and "RightButton" or "LeftButton")
        for _, e in ipairs(label and world.menu.entries or {}) do
            if e.text == label then
                return e.onClick()
            end
        end
        assert(not label, "no entry " .. tostring(label))
    end

    --- The step open under the current one, or nil.
    local function openStep(ns)
        for _, e in ipairs(ns.StepPanel.View().next) do
            if e.card then
                return e.step.index
            end
        end
    end

    --- The current step's index.
    local function currentIndex(ns)
        return ns.StepPanel.View().step.index
    end

    local function commodity(unit, qty, mine)
        return { itemID = 4338, unitPrice = unit, quantity = qty, numOwnerItems = mine or 0, auctionID = 1, owners = {},
            totalNumberOfOwners = 1, containsOwnerItem = (mine or 0) > 0, containsAccountItem = false }
    end

    --- The plan window's rows, in order, as { row, text } (cells joined, colors stripped).
    local function planRows()
        local list = {}
        for _, f in ipairs(frames) do
            if f.kind == "Button" and rawget(f, "num") and f.shown then
                local parts = {}
                for _, k in ipairs({ "num", "action", "item", "each", "total", "extra", "heading" }) do
                    local text = f[k].text
                    if text and text ~= "" then
                        parts[#parts + 1] = plain(text)
                    end
                end
                list[#list + 1] = { row = f, text = table.concat(parts, " ") }
            end
        end
        return list
    end

    local function rowWith(rows, pattern)
        for _, r in ipairs(rows) do
            if r.text:find(pattern) then
                return r
            end
        end
    end

    local function chatHas(chat, pattern)
        for _, line in ipairs(chat) do
            if plain(line):find(pattern) then
                return true
            end
        end
        return false
    end

    t.it("loads every .toc file and opens the plan window", function()
        local _, chat = setup(100 * 10000)
        t.eq(#chat, 0) -- data is fresh, nothing to warn about at login
        SlashCmdList.FOREVERAHPLANNER("plans")
        local summary = find("FontString", function(f) return f.text and f.text:find("Most gold by deadline") end)
        t.truthy(summary, "summary shows the default tab")
        t.truthy(find("FontString", function(f) return f.text and plain(f.text) == "PROFIT" end), "figures row")
        t.truthy(find("FontString", function(f) return f.text and plain(f.text):find("^RISK  [A-Z]+$") end),
            "the risk level sits in the label")
        local rows = planRows()
        t.eq(rows[1].text, "1 Go to the Alliance AH", "step 1 takes you there; no heading")
        -- One unit: its total only, at the plan's expected price (the max is in the step panel).
        t.eq(rows[2].text, "2 Buy 1 x item 13926 2g 81s 25c", "unknown names fall back to the id")
        t.truthy(rowWith(rows, "Buy 23 x Mageweave Cloth"), "steps name items")
        t.truthy(rowWith(rows, "Post 23 x Mageweave Cloth 13s 50c 3g 10s 50c 24 h"), "each, then in all")
        local trip = rowWith(rows, "^7 Go to a Blackwater AH$")
        t.truthy(trip, "the trip spans the row")
        -- Hover: the item's own tooltip plus what the row leaves out.
        rows[2].row.scripts.OnEnter(rows[2].row)
        t.eq(GameTooltip.item, 13926)
        t.truthy(plain(table.concat(GameTooltip.lines, "\n")):find("Follow this plan to track its steps"))
        trip.row.scripts.OnEnter(trip.row)
        t.truthy(plain(table.concat(GameTooltip.lines, "\n")):find("Round trip planned at 8 min"), "travel time shown")
        t.eq(GameTooltip.titleWraps, true, "a long step title wraps instead of widening the tooltip")
        rows[2].row.scripts.OnClick(rows[2].row) -- not followed: says how to follow
        t.truthy(chat[#chat]:find("Follow this plan"))
        -- The right-click menu: highlight, then Open in the step panel, greyed out and saying why.
        rows[2].row.scripts.OnClick(rows[2].row, "RightButton")
        t.truthy(world.menu.owner == rows[2].row, "at the row")
        t.eq({ world.menu.entries[1].text, world.menu.entries[2].text, world.menu.entries[2].enabled },
            { "Highlight related steps", "Open in the step panel (Follow this plan first)", false })
    end)

    t.it("the right-click menu highlights a step and the steps tied to it, and clears it", function()
        setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        local function shade(r)
            return r.row.sel.color[4]
        end
        local function fromMenu(r, text)
            r.row.scripts.OnClick(r.row, "RightButton")
            local e = world.menu.entries[1]
            t.eq(e.text, text)
            e.onClick()
        end
        local buy, post = rowWith(planRows(), "Buy 23 x Mageweave Cloth"), rowWith(planRows(), "Post 23 x Mageweave Cloth")
        local other = rowWith(planRows(), "^2 Buy 1 x item 13926")
        fromMenu(buy, "Highlight related steps")
        t.truthy(shade(buy) > shade(post) and shade(post) > 0, "the step, then what needs it")
        t.eq(shade(other), 0, "an unrelated step")
        for _, r in ipairs(planRows()) do
            t.eq(r.row.stripe.shown, shade(r) == 0, "no stripe under a highlight: " .. r.text)
        end
        fromMenu(post, "Highlight related steps")
        t.truthy(shade(post) > shade(buy) and shade(buy) > 0, "the post now, and the buy it needs")
        SlashCmdList.FOREVERAHPLANNER("plans") -- a redraw keeps it
        t.truthy(shade(rowWith(planRows(), "Post 23 x Mageweave Cloth")) > 0)
        post.row.scripts.OnClick(post.row) -- a left click leaves it
        t.truthy(shade(post) > 0)
        fromMenu(post, "Clear the highlight")
        t.eq({ shade(buy), shade(post) }, { 0, 0 })
    end)

    t.it("the followed tab marks done and current steps; a click (or its menu) opens the step panel on it", function()
        local ns = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        local rows = planRows()
        t.truthy(rows[1].row.mark.text:find("NextPage"), "current step arrow")
        click("Done") -- the panel's Done on step 1, the trip to the Alliance AH
        rows = planRows()
        t.truthy(rows[1].row.mark.text:find("ReadyCheck"), "done check")
        t.truthy(rows[2].row.mark.text:find("NextPage"))
        local sale = rowWith(rows, "^6 Sell")
        sale.row.scripts.OnClick(sale.row)
        t.eq({ currentIndex(ns), openStep(ns) }, { 2, 6 }, "open under the current step")
        clickRow(5) -- another one instead, then the menu's Open in the step panel
        t.eq(openStep(ns), 5)
        sale.row.scripts.OnClick(sale.row, "RightButton")
        local open = world.menu.entries[2]
        t.eq({ open.text, open.enabled }, { "Open in the step panel", true })
        open.onClick()
        t.eq(openStep(ns), 6)
    end)

    t.it("each plan's input is edited in the window", function()
        local _, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        local input = find("EditBox", function() return true end)
        local function shows(label, value, unit)
            t.truthy(find("FontString", function(f) return f.text and plain(f.text) == label end), label)
            t.truthy(find("FontString", function(f) return f.text and plain(f.text) == unit end), unit)
            t.eq(input.text, value)
        end
        shows("Window", "3", "days") -- the default tab, most gold by deadline
        click("Quickest")
        shows("Profit goal", "100", "g")
        input.scripts.OnEnter(input) -- the tooltip says what it is (profit, not a balance)
        t.truthy(plain(table.concat(GameTooltip.lines, " ")):find("profit the quickest%-gold plan aims to make"))
        input:SetFocus()
        input:SetText("250")
        input.scripts.OnEnterPressed(input)
        t.eq(ForeverAHPlannerDB.settings.goldTargetCopper, 250 * 10000)
        t.truthy(find("FontString", function(f) return f.text and plain(f.text) == "Quickest gold" end))
        click("Investments")
        shows("Pays back in", "14", "days")
        input:SetFocus()
        input:SetText("99")
        input.scripts.OnEnterPressed(input)
        t.truthy(chat[#chat]:find("payback must be between 1 and 60 days"))
        t.eq(ForeverAHPlannerDB.settings.paybackDays, 14)
        t.eq(input.text, "14", "back to the saved value")
    end)

    t.it("Max risk: a menu on Quickest and Deadline, each plan its own", function()
        local ns, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        local risk = find("Button", function(f)
            local text = rawget(f, "text")
            return type(text) == "string" and plain(text) == "Max risk: high"
        end)
        t.truthy(risk and risk.shown, "on Deadline, the default tab")
        risk.scripts.OnClick(risk)
        local labels = {}
        for _, e in ipairs(world.menu.entries) do
            labels[#labels + 1] = plain(e.text):match("^(%a+)")
            t.truthy(e.radio, "radio buttons")
        end
        t.eq(labels, { "low", "medium", "high" })
        local a = world.menu.anchor
        t.truthy(a and a[1] == "TOPLEFT" and a[2] == risk and a[3] == "BOTTOMLEFT",
            "under the button, left edges aligned")
        local opened = world.menu
        risk.scripts.OnClick(risk)
        t.eq({ world.menu == opened, opened.frame.shown }, { true, false }, "a second click closes it")
        risk.scripts.OnClick(risk)
        t.truthy(world.menu ~= opened, "a third opens it again")
        -- In game the press closes the menu before the button sees it, every time. A frame
        -- passes between presses: run the parentless OnUpdate (Compat's menu watcher).
        local function nextFrame()
            for _, f in ipairs(frames) do
                if rawget(f, "parent") == nil and f.scripts.OnUpdate then
                    f.scripts.OnUpdate(f)
                end
            end
        end
        for round = 1, 2 do
            nextFrame()
            opened = world.menu
            opened.frame:Hide()
            risk.scripts.OnMouseDown(risk)
            risk.scripts.OnClick(risk)
            t.truthy(world.menu == opened, "a press that closed it doesn't reopen it, round " .. round)
            nextFrame()
            risk.scripts.OnMouseDown(risk)
            risk.scripts.OnClick(risk)
            t.truthy(world.menu ~= opened, "the next press opens it, round " .. round)
        end
        t.eq({ world.menu.entries[1].isSelected(), world.menu.entries[3].isSelected() }, { false, true },
            "the current level is the filled one")
        world.menu.entries[2].onClick()
        t.eq(ForeverAHPlannerDB.settings.riskMost, "medium")
        t.eq(plain(risk.text), "Max risk: medium")
        t.eq(ns.BuildPlans().plans.most.riskCap, "medium", "the plans were rebuilt with it")
        click("Quickest")
        t.eq(plain(risk.text), "Max risk: high", "Quickest keeps its own")
        click("Investments")
        t.eq(risk.shown, false, "only on Quickest and Deadline")
        SlashCmdList.FOREVERAHPLANNER("set risk quickest low")
        t.eq(ForeverAHPlannerDB.settings.riskQuickest, "low")
        t.truthy(chatHas(chat, "Quickest gold: max risk low%."))
        SlashCmdList.FOREVERAHPLANNER("set risk deadline extreme")
        t.truthy(chatHas(chat, "Use /fahp set risk <quickest|deadline> <low|medium|high>%. Now: quickest low, deadline"
            .. " medium%."))
    end)

    t.it("switches tabs, replans and closes", function()
        setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        local tab = find("Button", function(f) return f.text == "Investments" end)
        tab.scripts.OnClick(tab)
        t.truthy(find("FontString", function(f) return f.text and f.text:find("Investments") end))
        -- The selected tab glows instead of greying out; the one left is plain again.
        t.eq({ tab.enabled, tab.locked }, { true, true })
        t.eq(find("Button", function(f) return f.text == "Quickest" end).locked, false)
        local replan = find("Button", function(f) return f.text == "Replan" end)
        replan.scripts.OnClick(replan)
        SlashCmdList.FOREVERAHPLANNER("plans")
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        t.eq(window.shown, false)
    end)

    t.it("prints plans to chat and reads settings", function()
        local _, chat = setup(0)
        SlashCmdList.FOREVERAHPLANNER("plans chat")
        t.eq(#chat, 4)
        t.truthy(chat[1]:find("No gold on this character"))
        SlashCmdList.FOREVERAHPLANNER("set target 250")
        t.eq(ForeverAHPlannerDB.settings.goldTargetCopper, 250 * 10000)
        SlashCmdList.FOREVERAHPLANNER("set window 99")
        t.truthy(chat[#chat]:find("between 1 and 14"))
        SlashCmdList.FOREVERAHPLANNER("set travel 5")
        t.eq(ForeverAHPlannerDB.settings.travelMinutes, 5)
        SlashCmdList.FOREVERAHPLANNER("set payback 9")
        t.eq(ForeverAHPlannerDB.settings.paybackDays, 9)
        SlashCmdList.FOREVERAHPLANNER("set")
        t.truthy(chatHas(chat, "/fahp set payback"))
        t.truthy(chatHas(chat, "/fahp set risk <quickest|deadline> <low|medium|high>"))
        t.truthy(chatHas(chat, "/fahp set stepopacity <0%-100>"))
        t.truthy(chatHas(chat, "/fahp set nextsteps <0%-10>.*now 5"))
    end)

    t.it("follows a plan at the auction house: live checks, bag tracking, travel", function()
        local _, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow") -- the default tab: most gold by deadline
        t.truthy(chatHas(chat, "Following Most gold by deadline"))
        t.truthy(chatHas(chat, "Step 1 of 8: Go to the Alliance AH"))
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        t.eq(#run.steps, 8)

        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW") -- step 1 done: you're at the Alliance AH
        t.eq(run.steps[1].status, "done")
        t.truthy(chatHas(chat, "Step 2 of 8: Buy up to 1 x item 13926"))
        t.truthy(panelText():find("Buy 1 x item 13926"), "panel shows step 2")
        t.truthy(not panelText():find("Click the item's icon"), "the icon's tooltip says it")
        fire("COMMODITY_PURCHASED", 13926, 1)
        t.eq(run.steps[2].status, "done")
        t.truthy(chatHas(chat, "Step 3 of 8: Buy up to 23 x |Hitem:4338"), "step 3 printed as a link")

        -- The window loads Mageweave listings: 15 at or below the 10s 14c max (2 of them yours).
        world.results[4338] = { commodity(700, 5), commodity(900, 10, 2), commodity(1050, 50) }
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4338)
        t.truthy(panelText():find("only 13 at or below 10s 14c%.%s+Buy 13: total 1g 7s"), panelText())
        t.eq(run.steps[3].qty, 13)
        -- Purchases arrive by mail on Forever: purchase signals count them, bags or not. The
        -- window's buy dialog holds what it confirmed; the "won" message names the item.
        AuctionHouseFrame.BuyDialog = { itemID = 4338, quantity = 6 }
        fire("COMMODITY_PURCHASE_SUCCEEDED")
        fire("AUCTION_HOUSE_SHOW_COMMODITY_WON_NOTIFICATION", "Mageweave Cloth", 6) -- same purchase
        t.truthy(panelText():find("Bought 6 of 13"), panelText())
        fire("AUCTION_HOUSE_SHOW_COMMODITY_WON_NOTIFICATION", "Linen Cloth", 50) -- another item: ignored
        -- The window reloads the listings after a buy, here showing none left at or below the
        -- max: that reports, it doesn't end the step.
        world.results[4338] = { commodity(1050, 50) }
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4338)
        t.eq(run.steps[3].status, "todo")
        t.eq(run.steps[3].qty, 13)
        t.truthy(panelText():find("nothing more at or below 10s 14c%.%s+Press Done when finished"), panelText())
        AuctionHouseFrame.BuyDialog = { itemID = 4338, quantity = 7 }
        fire("COMMODITY_PURCHASE_SUCCEEDED")
        t.eq(run.steps[3].status, "done")
        t.truthy(chatHas(chat, "Step 3 done: bought 13%."))
        t.eq(run.steps[5].qty, 13) -- the post is capped to what was bought

        world.bags[4338] = 5 -- 8 still in the mailbox
        fire("COMMODITY_PURCHASED", 15226, 1) -- step 4
        t.eq(run.steps[4].status, "done")
        t.truthy(panelText():find("Post 13 x"), panelText())
        t.truthy(panelText():find("Only 5 in your bags: collect your purchases from the mailbox"), panelText())
        world.bags[4338] = 13
        fire("AUCTION_HOUSE_CLOSED") -- to the mailbox and back
        fire("AUCTION_HOUSE_SHOW")
        world.results[4338] = { commodity(1400, 10), commodity(1200, 2, 2) }
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4338)
        t.truthy(panelText():find("lowest 14s%.%s+Post 13 at 13s 99c each for 24 h"), panelText())
        t.truthy(panelText():find("Deposit 6s 50c for 24 h"), panelText())
        world.bags[4338] = 3
        fire("BAG_UPDATE_DELAYED")
        t.truthy(panelText():find("Posted 10 of 13"), panelText())
        world.bags[4338] = 0
        fire("BAG_UPDATE_DELAYED")
        click("Done") -- step 6, the vendor sale
        t.truthy(panelText():find("Go to a Blackwater AH"), panelText())
        t.truthy(panelText():find("Take with you:"), panelText())
        -- The list is rows like the plan window's: the item's tooltip on hover, Shift-click links.
        local itemRow = find("Button", function(f) return rawget(f, "itemId") == 13926 and f.shown end)
        t.truthy(itemRow and plain(itemRow.left.text) == "1 x item 13926", "a row per item")
        t.eq(plain(itemRow.right.text), "0 in bags")
        itemRow.scripts.OnEnter(itemRow)
        t.eq(GameTooltip.item, 13926)
        world.shift, world.typing = true, true
        local getInfo = C_Item.GetItemInfo
        C_Item.GetItemInfo = function(id) return "Golden Pearl", "|Hitem:" .. id .. "|h[Golden Pearl]|h" end
        itemRow.scripts.OnClick(itemRow)
        t.eq(world.inserted, "|Hitem:13926|h[Golden Pearl]|h")
        C_Item.GetItemInfo = getInfo
        world.shift, world.typing = false, false

        fire("AUCTION_HOUSE_CLOSED")
        world.npc = "goblin"
        fire("AUCTION_HOUSE_SHOW")
        t.eq(run.steps[7].status, "done")
        t.truthy(panelText():find("Post 1 x item 13926"), panelText()) -- the Blackwater post
        click("Skip")
        t.truthy(chatHas(chat, "Plan finished"))
    end)

    t.it("opening a later step's item doesn't move you; buying it or picking it to sell does", function()
        local ns, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        t.truthy(panelText():find("Buy 1 x item 13926"), panelText())
        -- The current step's own listings, which looking at another step's leaves on show.
        world.results[13926] = { commodity(100, 4) }
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 13926)
        t.truthy(panelText():find("4 listed at or below"), panelText())
        -- You open Mageweave (step 3) on the Buy tab: still on step 2, with a note.
        world.results[4338] = { commodity(700, 30) }
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4338)
        t.truthy(panelText():find("Buy 1 x item 13926"), panelText())
        t.truthy(panelText():find("Mageweave Cloth%]|h is for step 3: buy it and the panel moves there%."), panelText())
        -- Opening step 3 shows its live check; you're still on step 2, its prices still there.
        clickRow(3)
        t.truthy(panelText():find("30 listed at or below"), panelText())
        t.truthy(panelText():find("4 listed at or below"), panelText())
        t.eq({ currentIndex(ns), openStep(ns) }, { 2, 3 })
        -- Buying it moves you there and counts.
        AuctionHouseFrame.BuyDialog = { itemID = 4338, quantity = 23 }
        fire("COMMODITY_PURCHASE_SUCCEEDED")
        t.truthy(chatHas(chat, "Step 3 done: bought 23%."))
        t.truthy(panelText():find("Buy 1 x item 13926"), "back to plan order")
        -- Mailbox, back to the AH, Mageweave picked on the Sell tab: its post (step 5) comes up.
        fire("AUCTION_HOUSE_CLOSED")
        world.bags[4338] = 23
        fire("AUCTION_HOUSE_SHOW")
        AuctionHouseFrame.displayMode = AuctionHouseFrameDisplayMode.CommoditiesSell
        world.results[4338] = { commodity(1400, 10) }
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4338)
        t.truthy(panelText():find("Post 23 x"), panelText())
        t.truthy(panelText():find("lowest 14s"), panelText())
        world.bags[4338] = 0
        fire("BAG_UPDATE_DELAYED")
        t.eq(run.steps[5].status, "done")
        t.truthy(panelText():find("Buy 1 x item 13926"), panelText())
        AuctionHouseFrame.displayMode = AuctionHouseFrameDisplayMode.Buy
        -- Step 4's item: looking leaves you on step 2; buying it (the "won" message names it)
        -- finishes step 4 and returns.
        world.results[15226] = { commodity(1000, 1) }
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 15226)
        t.truthy(panelText():find("Buy 1 x item 13926"), panelText())
        AuctionHouseFrame.BuyDialog = { itemID = 15226, quantity = 1 }
        fire("COMMODITY_PURCHASE_SUCCEEDED")
        t.eq(run.steps[4].status, "done")
        t.truthy(panelText():find("Buy 1 x item 13926"), panelText())
        -- Buying step 2's pearl: its post is at Blackwater, so opening it again here says so
        -- instead of doing nothing.
        world.results[13926] = { commodity(100, 1) }
        AuctionHouseFrame.BuyDialog = { itemID = 13926, quantity = 1 }
        fire("COMMODITY_PURCHASE_SUCCEEDED")
        t.eq(run.steps[2].status, "done")
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 13926)
        t.truthy(panelText():find("item 13926 is for step 8: post it at the Blackwater AH%."), panelText())
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 15226) -- step 6's item: the vendor sale
        t.truthy(not panelText():find("is for step 8"), panelText())
        -- An item with no ready step at this house changes nothing.
        world.npc = "goblin"
        fire("AUCTION_HOUSE_SHOW")
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4338) -- nothing for Mageweave at Blackwater
        t.truthy(not panelText():find("Post 20"), panelText())
    end)

    t.it("the step panel stays open, docks at the AH, and opens other steps", function()
        local ns, chat = setup(100 * 10000)
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        t.truthy(panel and panel.shown, "open from login")
        t.truthy(find("FontString", function(f) return f.text and f.text:find("No plan being followed") end))
        menu("Plans") -- opens the plan window from the panel
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        t.truthy(window and window.shown)
        click("Follow")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        t.truthy(chatHas(chat, "Following Most gold"))

        -- Action words are colored, one color each.
        t.truthy(find("FontString", function(f)
            return f.text and f.text:find("|c" .. ns.Style.ACTION_COLORS.buy .. "Buy|r", 1, true)
        end), "Buy in its color")
        t.truthy(ns.Style.StepText({ type = "post", qty = 1, itemId = 4338, price = 100, minPrice = 50, where = "own" })
            :find("|c" .. ns.Style.ACTION_COLORS.post .. "Post|r", 1, true))

        t.truthy(panelText():find("Go to the Alliance AH"), "step 1: not at the AH yet")
        clickRow(3) -- open step 3, Mageweave (ready: nothing before it); step 1 stays open
        t.truthy(panelText():find("Buy 23 x"), panelText())
        t.truthy(panelText():find("Step 3  |  Alliance AH"), panelText())
        t.truthy(panelText():find("Go to the Alliance AH"), panelText())
        clickRow(6) -- one other step at a time
        t.truthy(panelText():find("Step 6  |  Any vendor"), panelText())
        t.truthy(panelText():find("Waiting for step 4"), panelText())
        t.truthy(not panelText():find("Buy 23 x"), panelText())
        local close = rawget(rawget(panel, "other"), "close")
        close.scripts.OnClick(close) -- its header closes it
        t.eq(openStep(ns), nil)
        clickRow(3)
        click("Do now") -- step 3 becomes current
        t.eq(run.focus, 3)
        t.eq({ currentIndex(ns), openStep(ns) }, { 3, nil })
        t.truthy(panelText():find("Buy 23 x"), panelText())
        menu("Stop following")
        t.eq(ForeverAHPlannerDB.chars["Tester-"].run, nil)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        run = ForeverAHPlannerDB.chars["Tester-"].run
        clickRow(3, "Do step 3 now")
        clickRow(4, "Mark done") -- a later step, from its row: you stay on the current one
        t.eq(run.steps[4].status, "done")
        t.truthy(panelText():find("Buy 23 x"), panelText())

        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        fire("AUCTION_HOUSE_CLOSED")
        t.truthy(panel.shown, "stays open when the AH closes")
        SlashCmdList.FOREVERAHPLANNER("step") -- closed by you: stays closed, even at the AH
        t.eq(panel.shown, false)
        t.eq(ForeverAHPlannerDB.ui.stepHidden, true)
        fire("AUCTION_HOUSE_SHOW")
        t.eq(panel.shown, false)
        SlashCmdList.FOREVERAHPLANNER("step")
        t.eq(panel.shown, true)
    end)

    t.it("panel title names the plan and step; Plans opens on the plan you follow", function()
        local ns = setup(100 * 10000)
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        t.eq(ns.StepPanel.Title(), "Forever AH Planner")
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Quickest")
        click("Follow")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        t.eq(ns.StepPanel.Title(), "Quickest gold - 0 of " .. #run.steps)
        local title = find("FontString", function(f) return f.text == ns.StepPanel.Title() end)
        t.truthy(title, "the title is drawn")
        click("Deadline") -- look at another plan, then Plans goes back to the followed one
        menu("Plans")
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        t.eq(window.shown, true)
        t.truthy(find("FontString", function(f) return f.text and f.text:find("^|cffffd100Quickest gold") end))
        menu("Plans") -- already on it: closes
        t.eq(window.shown, false)
        click("Done")
        t.eq(ns.StepPanel.Title(), "Quickest gold - 1 of " .. #run.steps)
        menu("Plans")
        t.eq(window.shown, true)
        t.truthy(panel.shown)
    end)

    t.it("the next steps show as rows under the current one, as many as the setting says", function()
        local ns = setup(100 * 10000)
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        t.eq({ nextRows(), panel.more.shown }, { {}, false }, "no plan: none")
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        local rows = nextRows()
        t.eq(#rows, 5)
        t.eq(rows[1], "2 Buy item 13926 2g 81s", "number, title, and one value: what it costs")
        t.eq(plain(ns.Style.StepTitle({ type = "travel", where = "vendor", detour = true, npc = "Wenna Silkbeard",
            place = "Wetlands" })), "Go to Wetlands (Wenna Silkbeard)", "where first: a cut row loses who")
        t.eq(plain(ns.Style.StepTitle({ type = "travel", where = "own", back = true, place = "Ironforge" })),
            "Go back to Ironforge (Alliance AH)")
        t.eq(rows[4], "5 Post 23 x Mageweave Cloth 3g 10s", "what it brings in")
        t.eq({ panel.more.shown, panel.more.text }, { true, "+ 2 more steps" })
        -- A step finished: the rest shift up.
        click("Done")
        t.eq(currentIndex(ns), 2)
        t.truthy(nextRows()[1]:find("^3 Buy 23 x"), nextRows()[1])
        t.eq(nextRows()[5], "7 Go to a Blackwater AH", "an untimed trip has no value")
        -- Hovering a row says what it leaves out, as the plan window's rows do.
        local row = find("Button", function(f) return rawget(f, "isNextRow") and f.step.index == 3 end)
        row.scripts.OnEnter(row)
        local tip = plain(table.concat(GameTooltip.lines, "\n"))
        t.truthy(GameTooltip.item == 4338 and tip:find("Buy up to 23 x") and tip:find("Risk: "), tip)
        ForeverAHPlannerDB.chars["Tester-"].run.steps[3].done = 5
        ns.StepPanel.Render()
        t.truthy(nextRows()[1]:find("^3 Buy 23 x Mageweave Cloth  5/23 "), "partly done: how far")
        -- The setting, from /fahp set or its slider; saved account-wide.
        SlashCmdList.FOREVERAHPLANNER("set nextsteps 2")
        t.eq({ #nextRows(), panel.more.text, ForeverAHPlannerDB.ui.nextSteps }, { 2, "+ 4 more steps", 2 })
        clickSettings()
        local label = find("FontString", function(f) return f.text == "Next steps shown" end)
        local slider = find("Slider", function(f) return f.parent == label.parent end)
        slider.scripts.OnValueChanged(slider, 0, true)
        t.eq({ #nextRows(), panel.more.text }, { 0, "+ 6 more steps" })
        -- A step not listed, opened from the plan window: last, open.
        ns.StepPanel.ShowStep(6)
        t.eq({ openStep(ns), panel.more.text }, { 6, "+ 5 more steps" })
        t.truthy(panelText():find("Step 6  |  Any vendor"), panelText())
        slider.scripts.OnValueChanged(slider, 5, true)
        t.eq(ForeverAHPlannerDB.ui.nextSteps, nil, "the default")
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        window:Hide()
        panel.more.scripts.OnClick(panel.more)
        t.eq(window.shown, true, "the line under the rows opens the plan window")
    end)

    t.it("the panel folds to its header, shows only figures with a value, and hides from its menu", function()
        local ns = setup(100 * 10000)
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        t.eq(rawget(panel, "template"), nil, "no window: the quest tracker's header over the game")
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        clickRow(3)
        t.truthy(panelText():find("%- Bought 0 of 23") and panelText():find("Max price 10s 14c\nTotal "), panelText())
        panel.fold.scripts.OnClick(panel.fold)
        t.eq({ panelText(), #nextRows(), panel.more.shown }, { ns.StepPanel.Title(), 0, false }, "only the header")
        t.eq(ForeverAHPlannerDB.ui.stepFolded, true, "remembered")
        ns.StepPanel.ShowStep(5) -- a click in the plan window unfolds it
        t.eq({ openStep(ns), #nextRows() }, { 5, 4 })
        menu("Hide the steps")
        t.eq({ panel.shown, ForeverAHPlannerDB.ui.stepHidden }, { false, true })
        SlashCmdList.FOREVERAHPLANNER("step")
        t.eq(panel.shown, true)
        -- A long item list shows 8 at a time; the wheel moves through it.
        local items = {}
        for i = 1, 20 do
            items[i] = { itemId = 1000 + i, qty = 1 }
        end
        ns.StepPanel.Start({ kind = "most", title = "Most", steps = { { type = "collect", where = "bank", qty = 20,
            items = items } } })
        local function listed()
            local ids = {}
            for _, row in ipairs(panel.current.listRows) do
                ids[#ids + 1] = row.shown and row.itemId or nil
            end
            return { #ids, ids[1], ids[#ids] }
        end
        t.eq(listed(), { 8, 1001, 1008 })
        t.truthy(panelText():find("1%-8 of 20"), panelText())
        local row = panel.current.listRows[1]
        row.scripts.OnMouseWheel(row, -1)
        t.eq(listed(), { 8, 1002, 1009 })
        for _ = 1, 30 do
            row.scripts.OnMouseWheel(row, -1)
        end
        t.eq(listed(), { 8, 1013, 1020 }, "stops at the end")
    end)

    t.it("a recipe's facts are rows, without a profit of nothing", function()
        local ns = setup(100 * 10000)
        local buy = { type = "buy", where = "own", key = "4338", itemId = 4338, qty = 1, price = 35600, avgBuy = 15028,
            teaches = 17187, level = 95, perDay = 0 }
        ns.StepPanel.Start({ kind = "level", title = "Leveling", steps = { buy } })
        t.truthy(panelText():find("Total 1g 50s 28c\nTeaches Transmute: Arcanite %(95%)\n"), panelText())
        t.truthy(not panelText():find("a day"), "a recipe learned to level earns nothing itself")
        buy.perDay, buy.payback = 12000, 3
        ns.StepPanel.Start({ kind = "level", title = "Leveling", steps = { buy } })
        t.truthy(panelText():find("Nets after risk 1g 20s a day\nPays for itself in 3 days"), panelText())
    end)

    t.it("snaps to the auction house and the bank, each a setting", function()
        local ns = setup(100 * 10000)
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        local at
        rawset(panel, "SetPoint", function(_, _, relativeTo) at = relativeTo end)
        BankFrame = CreateFrame("Frame", "BankFrame")
        fire("BANKFRAME_OPENED")
        t.truthy(at == BankFrame, "beside the bank")
        fire("BANKFRAME_CLOSED")
        t.truthy(at == UIParent, "back to its place")
        SlashCmdList.FOREVERAHPLANNER("plans")
        clickSettings()
        local function box(label)
            local fs = find("FontString", function(f) return f.text == label end)
            return find("CheckButton", function(f) return f.parent == fs.parent end)
        end
        local bank = box("Snap to the bank")
        t.eq({ bank.checked, box("Snap to the auction house").checked }, { true, true }, "on by default")
        fire("BANKFRAME_OPENED")
        bank:SetChecked(false)
        bank.scripts.OnClick(bank)
        t.truthy(at == UIParent, "at once")
        t.eq(ForeverAHPlannerDB.ui.stepSnapBank, false)
        fire("BANKFRAME_CLOSED")
        BankFrame:Hide() -- a bag addon shows its own bank
        SlashCmdList.FOREVERAHPLANNER("set snapbank on")
        fire("BANKFRAME_OPENED")
        t.truthy(at == UIParent, "no bank window to sit beside")
        fire("BANKFRAME_CLOSED")
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        t.truthy(at == AuctionHouseFrame)
        SlashCmdList.FOREVERAHPLANNER("set snapah off")
        t.truthy(at == UIParent)
        t.eq(ns.GetStepOption("snapah"), false)
        BankFrame = nil
    end)

    t.it("hides in combat and in instances, and comes back unless you closed it", function()
        local ns = setup(100 * 10000)
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        fire("PLAYER_REGEN_DISABLED")
        t.eq({ panel.shown, ForeverAHPlannerDB.ui.stepHidden }, { false, nil }, "hidden, not closed")
        fire("PLAYER_REGEN_ENABLED")
        t.eq(panel.shown, true)
        fire("PLAYER_REGEN_DISABLED")
        SlashCmdList.FOREVERAHPLANNER("step")
        t.eq(panel.shown, true, "asked for mid-fight")
        fire("PLAYER_REGEN_ENABLED")
        t.eq(panel.shown, true)
        ns.StepPanel.ToggleShown() -- closed by you
        fire("PLAYER_REGEN_DISABLED")
        fire("PLAYER_REGEN_ENABLED")
        t.eq(panel.shown, false, "stays closed")
        ns.StepPanel.ToggleShown()
        IsInInstance = function() return true, "party" end
        fire("PLAYER_ENTERING_WORLD")
        t.eq(panel.shown, false)
        fire("PLAYER_REGEN_DISABLED")
        fire("PLAYER_REGEN_ENABLED")
        t.eq(panel.shown, false, "still in the dungeon")
        SlashCmdList.FOREVERAHPLANNER("set hideinstance off")
        t.eq(panel.shown, true)
        IsInInstance = nil
        SlashCmdList.FOREVERAHPLANNER("set hidecombat off")
        fire("PLAYER_REGEN_DISABLED")
        t.eq(panel.shown, true)
    end)

    t.it("Get steps list their items and risks their reasons on hover; a new current step flashes", function()
        local ns = setup(100 * 10000)
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        ns.StepPanel.Start({ kind = "most", title = "Most", steps = {
            { type = "buy", where = "own", key = "4338", itemId = 4338, qty = 2, price = 700,
                risk = { level = "medium", amount = 12300, why = { "few sales seen", "slow to sell" } } },
            { type = "collect", where = "bank", qty = 7, items = { { itemId = 4338, qty = 5 }, { itemId = 765, qty = 2 } } },
        } })
        t.eq(rawget(panel.current.flash, "plays"), nil, "not when a plan is just followed")
        clickRow(2)
        t.truthy(panelText():find("Items 7 %(2 kinds%)"), panelText())
        t.truthy(panelText():find("Risk medium, 1g 23s\n") and not panelText():find("few sales"), panelText())
        local function hovered(card, label)
            for _, fact in ipairs(card.facts) do
                if plain(fact.label.text) == label then
                    t.eq(fact.hover.shown, true, label)
                    fact.hover.scripts.OnEnter(fact.hover)
                    return plain(table.concat(GameTooltip.lines, "\n"))
                end
            end
        end
        t.truthy(hovered(panel.other, "Items"):find("5 x Mageweave Cloth\n2 x item 765"))
        t.eq(hovered(panel.current, "Risk"), "Risk: medium, 1g 23s\n- few sales seen\n- slow to sell")
        t.eq(panel.current.facts[1].hover.shown, false, "Max price has nothing more")
        click("Done")
        t.eq(rawget(panel.current.flash, "plays"), 1)
        ns.StepPanel.Render()
        t.eq(rawget(panel.current.flash, "plays"), 1, "once")
    end)

    t.it("Craft and Level steps say how long their casts left take", function()
        local ns = setup(100 * 10000)
        local ms = { [2330] = 25000, [17187] = 3000 }
        C_Spell.GetSpellInfo = function(id) return ms[id] and { castTime = ms[id] } or nil end
        local level = { type = "level", skillLine = 171, from = 60, to = 90, qty = 30, segments = {
            { spellId = 2330, from = 60, to = 80, casts = 24 }, { spellId = 17187, from = 80, to = 90, casts = 40 } } }
        ns.StepPanel.Start({ kind = "level", title = "Leveling", steps = {
            { type = "craft", itemId = 118, spellId = 2330, qty = 20, reagents = {} }, level } })
        t.truthy(panelText():find("Time left 9 min"), panelText()) -- 20 x 25 s
        t.truthy(nextRows()[1]:find("to 90 12 min$"), nextRows()[1]) -- 24 x 25 s + 40 x 3 s
        for _ = 1, 18 do
            fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2330)
        end
        t.truthy(panelText():find("Time left 50 s"), "counts down: " .. panelText())
        level.done = 10 -- halfway through the first stretch
        t.eq(ns.Style.CastTime(level), "7 min")
        ms[17187] = nil
        t.eq(ns.Style.CastTime(level), nil, "one recipe's time unknown: no total")
        t.eq(plain(ns.Style.StepValue(level)), "64 casts")
        t.eq(ns.Style.CastTime({ type = "craft", spellId = 2330, qty = 200 }), "1 h 24 min")
    end)

    t.it("Craft and Level steps link to their recipe in the profession window", function()
        local ns, chat = setup(100 * 10000)
        local loads, triggered = 0, nil
        ProfessionsFrame = nil
        ProfessionsFrame_LoadUI = function()
            loads = loads + 1
            ProfessionsFrame = { BookPage = { IsShown = function() return world.bookShown == true end } }
        end
        EventRegistry = { TriggerEvent = function(_, event) triggered = event end }
        ns.StepPanel.Start({ kind = "level", title = "Leveling", steps = {
            { type = "craft", itemId = 118, spellId = 2330, qty = 1, reagents = {} },
            { type = "level", skillLine = 171, from = 60, to = 90, qty = 30, segments = {
                { spellId = 17187, from = 60, to = 90, casts = 40 } } },
            { type = "buy", itemId = 4338, key = "4338", qty = 1, price = 100, maxPrice = 100, where = "faction" } } })
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        local link = panel.current.recipe
        t.eq({ link.shown, plain(panel.current.sub.text) }, { true, "Step 1" })
        link.scripts.OnClick(link)
        t.eq({ world.openedRecipe, loads, triggered }, { 2330, 1, nil })
        world.bookShown = true -- the window is on its page of professions: turned to the recipes
        link.scripts.OnClick(link)
        t.eq({ loads, triggered }, { 1, "Professions.ShowSelectedCraftingPage" })
        world.openedRecipe, world.professionMissing = nil, true
        link.scripts.OnClick(link)
        t.eq(world.openedRecipe, nil)
        t.truthy(chatHas(chat, "you don't have its profession"))
        world.professionMissing = nil
        local inCombat = UnitAffectingCombat
        UnitAffectingCombat = function() return true end
        link.scripts.OnClick(link)
        UnitAffectingCombat = inCombat
        t.eq(world.openedRecipe, nil)
        t.truthy(chatHas(chat, "in combat"))
        -- A Level step's is the recipe for your skill now.
        ns.StepPanel.ShowStep(2)
        panel.other.recipe.scripts.OnClick(panel.other.recipe)
        t.eq(world.openedRecipe, 17187)
        ns.StepPanel.ShowStep(3)
        t.eq(panel.other.recipe.shown, false, "nothing to craft in a buy")
        ProfessionsFrame, ProfessionsFrame_LoadUI, EventRegistry = nil, nil, nil
    end)

    t.it("Undo reopens a step marked done by mistake, from the panel or the plan window", function()
        local ns, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Quickest")
        click("Follow")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        local first = ns.Run.Current(run, 0)
        local index = first.index
        click("Done")
        t.eq(first.status, "done")
        t.eq(find("Button", function(f) return f.text == "Undo" end), nil, "on the next step: Done")
        ns.StepPanel.ShowStep(index) -- opened from the plan window
        click("Undo")
        t.eq(first.status, "todo")
        t.truthy(chatHas(chat, "Step " .. index .. " reopened"))
        t.eq({ currentIndex(ns), openStep(ns) }, { index, nil })
        -- The menu undoes the last step finished.
        t.eq(menu("Undo the last step").enabled, false, "nothing to undo")
        click("Done")
        menu("Undo step " .. index)
        t.eq({ first.status, currentIndex(ns) }, { "todo", index })
        -- The plan window's right-click menu does the same.
        click("Skip")
        t.eq(first.status, "skipped")
        local r = rowWith(planRows(), "^" .. index .. " ")
        r.row.scripts.OnClick(r.row, "RightButton")
        local entry = world.menu.entries[3]
        t.eq({ entry.text, entry.enabled }, { "Undo the skip", true })
        entry.onClick()
        t.eq(first.status, "todo")
        r.row.scripts.OnClick(r.row, "RightButton")
        t.eq({ world.menu.entries[3].text, world.menu.entries[3].enabled }, { "Mark not done", false })
    end)

    t.it("Done right after a step finished does nothing: a double-click can't finish the next one", function()
        local ns = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        local waiting
        C_Timer = { After = function(seconds, fn)
            if seconds == 0.5 then
                waiting = fn
            else
                fn()
            end
        end }
        click("Done")
        t.eq(currentIndex(ns), 2)
        click("Done")
        click("Skip")
        t.eq(currentIndex(ns), 2, "too soon")
        waiting()
        click("Done")
        t.eq(currentIndex(ns), 3)
    end)

    t.it("colors each coin amount, and leaves gray subtext plain", function()
        local ns = setup(100 * 10000)
        local S = ns.Style
        -- Icons by default: colored amount, then the coin's icon.
        t.eq(S.Money(12345), "|c" .. S.COIN_COLORS.g .. "1|r" .. S.COIN_ICONS.g .. " |c" .. S.COIN_COLORS.s .. "23|r"
            .. S.COIN_ICONS.s .. " |c" .. S.COIN_COLORS.c .. "45|r" .. S.COIN_ICONS.c)
        local text = S.StepText({ type = "post", qty = 2, itemId = 4338, price = 1350, minPrice = 816, where = "own" })
        t.truthy(text:find("|c" .. S.COIN_COLORS.s .. "13|r" .. S.COIN_ICONS.s, 1, true), text)
        t.truthy(text:find("not below 8s 16c)", 1, true), "subtext amount stays plain")
        -- /fahp coins switches to letters.
        SlashCmdList.FOREVERAHPLANNER("coins")
        t.eq(S.Money(12345), "|c" .. S.COIN_COLORS.g .. "1g|r |c" .. S.COIN_COLORS.s .. "23s|r |c"
            .. S.COIN_COLORS.c .. "45c|r")
        t.eq(S.MoneyShort(-500), "-|c" .. S.COIN_COLORS.s .. "5s|r")
        text = S.StepText({ type = "post", qty = 2, itemId = 4338, price = 1350, minPrice = 816, where = "own" })
        t.truthy(text:find("|c" .. S.COIN_COLORS.s .. "13s|r |c" .. S.COIN_COLORS.c .. "50c|r", 1, true), text)
        t.truthy(text:find("not below 8s 16c)", 1, true), "subtext amount stays plain")
    end)

    t.it("Replan on the followed plan updates its steps; plans are reused until something changes", function()
        local ns, chat = setup(100 * 10000)
        local first = ns.BuildPlans()
        t.truthy(ns.BuildPlans() == first, "unchanged: reused")
        t.truthy(ns.BuildPlans(true) ~= first, "forced: rebuilt")
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        local before = ForeverAHPlannerDB.chars["Tester-"].run
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        AuctionHouseFrame.BuyDialog = { itemID = 4338, quantity = 5 }
        clickRow(3, "Do step 3 now") -- Mageweave (step 1, the trip here, is done)
        fire("COMMODITY_PURCHASE_SUCCEEDED") -- 5 of 23 bought
        GetMoney = function() return 90 * 10000 end -- gold went down
        t.truthy(ns.BuildPlans() ~= first, "gold changed: rebuilt")
        click("Replan")
        local after = ForeverAHPlannerDB.chars["Tester-"].run
        t.truthy(after ~= before, "the followed plan was replaced")
        t.eq({ after.steps[1].type, after.steps[1].status }, { "travel", "done" }, "the trip: you're already there")
        t.eq(after.steps[2].type, "post")
        t.eq(after.steps[2].qty, 5, "the Mageweave already bought is still to be posted")
        t.truthy(chatHas(chat, "Plan updated: %d+ steps, 1 of them kept to sell what you already bought"))
    end)

    t.it("Replan from the step menu", function()
        local _, chat = setup(100 * 10000)
        t.eq(menu("Replan").enabled, false, "nothing followed")
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Quickest")
        click("Follow")
        local before = ForeverAHPlannerDB.chars["Tester-"].run
        menu("Replan")
        local after = ForeverAHPlannerDB.chars["Tester-"].run
        t.truthy(after ~= before)
        t.eq(after.kind, "quickest", "the same plan, rebuilt")
        t.truthy(chatHas(chat, "Plan updated"))
        -- A run of a plan kind removed since (Low risk, Gold / hour: 6 Dec 2026) says what to do.
        after.kind = "perhour"
        menu("Replan")
        t.truthy(chatHas(chat, "This kind of plan was removed: open /fahp plans, pick Quickest or Deadline"), chat[#chat])
        t.truthy(ForeverAHPlannerDB.chars["Tester-"].run == after, "kept as it is")
    end)

    t.it("the panel suggests a replan when a newer data file loads", function()
        local ns = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        t.truthy(not panelText():find("Replan suggested"), panelText())
        FAHP_Data.generatedAt = FAHP_Data.generatedAt + 3600 -- a sync and /reload later
        ns.StepPanel.Render()
        t.truthy(panelText():find("Replan suggested: new market data since this plan was made"), panelText())
        local before = ForeverAHPlannerDB.chars["Tester-"].run
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        panel.notice.scripts.OnClick(panel.notice) -- the bar replans
        t.truthy(ForeverAHPlannerDB.chars["Tester-"].run ~= before)
        t.truthy(not panelText():find("Replan suggested"), panelText())
    end)

    t.it("Replan on another tab leaves the followed plan alone", function()
        setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        local before = ForeverAHPlannerDB.chars["Tester-"].run
        click("Quickest")
        click("Replan")
        t.truthy(ForeverAHPlannerDB.chars["Tester-"].run == before)
    end)

    t.it("the step panel's headline, figures and progress", function()
        local ns = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW") -- step 1, the trip here, done
        click("Skip") -- step 2 and its vendor sale (5): on to step 3, Mageweave
        local v = ns.StepPanel.View()
        t.eq(v.icon, 4338)
        t.eq(plain(v.head), "Buy 23 x |Hitem:4338::::::::60:::::::::|h[Mageweave Cloth]|h")
        t.eq({ v.sub, ns.StepPanel.Title() }, { "Step 3  |  Alliance AH", "Most gold by deadline - 3 of 8" })
        t.eq({ v.figures[1][1], plain(v.figures[1][2]) }, { "MAX PRICE", "10s 14c" })
        t.eq(#v.figures, 2)
        t.eq(v.progress.text, "Bought 0 of 23")
        world.results[4338] = { commodity(700, 30) }
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4338)
        t.truthy(panelText():find("30 listed at or below 10s 14c%.\nBuy 23: total "), panelText())
        AuctionHouseFrame.BuyDialog = { itemID = 4338, quantity = 5 }
        fire("COMMODITY_PURCHASE_SUCCEEDED")
        t.truthy(panelText():find("Bought 5 of 23"), panelText())
        click("Skip") -- step 3 and its post (6)
        click("Skip") -- step 4 and its Blackwater post (8): only the trip is left
        v = ns.StepPanel.View()
        t.eq(plain(v.head), "Go to a Blackwater AH")
        t.eq(v.icon, "Interface\\Icons\\INV_Misc_Map_01")
        t.eq({ v.sub, #v.figures }, { "Step 7  |  8 min round trip", 0 })
        t.eq(v.progress, nil)
    end)

    t.it("a skipped buy stays out of replans until newer data loads", function()
        local ns, chat = setup(100 * 10000)
        local function buysMageweave(steps)
            for _, st in ipairs(steps) do
                if st.type == "buy" and st.key == "4338" and st.where == "own" then
                    return true
                end
            end
            return false
        end
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        clickRow(3, "Do step 3 now") -- the Mageweave buy
        click("Skip") -- e.g. nothing listed under the max
        t.truthy(chatHas(chat, "Skipped |Hitem:4338.*new plans leave it out at the Alliance AH until newer data loads"))
        menu("Replan")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        t.eq(buysMageweave(run.steps), false, "not planned again from the same data")
        t.eq(buysMageweave(ns.BuildPlans(true).plans.most.steps), false)
        FAHP_Data.generatedAt = GetServerTime() + 1 -- a sync built after the skip, then /reload
        t.eq(buysMageweave(ns.BuildPlans().plans.most.steps), true, "newer data: back in")
        t.eq(ForeverAHPlannerDB.chars["Tester-"].skipped["4338@own"], nil, "the expired skip is forgotten")
    end)

    t.it("Replan applies a value typed without Enter", function()
        setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Quickest")
        local input = find("EditBox", function() return true end)
        input:SetFocus()
        input:SetText("250")
        input:ClearFocus() -- clicking Replan takes the focus first (as in game)
        t.eq(ForeverAHPlannerDB.settings.goldTargetCopper, 250 * 10000)
        click("Replan")
        t.eq(ForeverAHPlannerDB.settings.goldTargetCopper, 250 * 10000)
        t.eq(input.text, "250")
        -- If the box still has the focus when Replan runs, Replan applies it itself.
        input:SetFocus()
        input:SetText("300")
        click("Replan")
        t.eq(ForeverAHPlannerDB.settings.goldTargetCopper, 300 * 10000)
        -- Escape cancels: the saved value comes back.
        input:SetFocus()
        input:SetText("7")
        input.scripts.OnEscapePressed(input)
        t.eq(ForeverAHPlannerDB.settings.goldTargetCopper, 300 * 10000)
        t.eq(input.text, "300")
    end)

    t.it("following at the AH finishes the trip there at once", function()
        local _, chat = setup(100 * 10000)
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        t.eq(run.steps[1].status, "done")
        t.truthy(chatHas(chat, "Step 2 of 8: Buy up to 1 x item 13926"))
    end)

    t.it("Reload data reloads the UI to load the newest data file", function()
        setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Reload data")
        t.eq(world.reloaded, true)
        t.truthy(not find("FontString", function(f) return f.text and f.text:find("Inputs: /fahp set") end))
    end)

    t.it("the plan window's Steps button; minimap button opens plans, drags, hides", function()
        local _, chat = setup(100 * 10000)
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        local mini = find("Button", function(f) return f.name == "ForeverAHPlannerMinimapButton" end)
        t.truthy(mini and mini.shown, "on the minimap from login")
        mini.scripts.OnClick(mini)
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        t.truthy(window and window.shown, "click opens the plans")
        local steps = find("Button", function(f) return f.text == "Steps" end)
        steps.scripts.OnClick(steps)
        t.eq(panel.shown, false, "the steps icon closes the panel")
        steps.scripts.OnClick(steps)
        t.eq(panel.shown, true)
        -- Drag: the button follows the cursor around the minimap's edge.
        world.cursorX, world.cursorY = 100, 200 -- straight above the minimap's center
        mini.scripts.OnDragStart(mini)
        mini.scripts.OnUpdate(mini)
        mini.scripts.OnDragStop(mini)
        t.near(ForeverAHPlannerDB.ui.minimapAngle, 90, 1e-9)
        SlashCmdList.FOREVERAHPLANNER("minimap")
        t.eq(mini.shown, false)
        t.truthy(chat[#chat]:find("Minimap button hidden"))
        SlashCmdList.FOREVERAHPLANNER("minimap")
        t.eq(mini.shown, true)
    end)

    t.it("Reload data reopens the plan window on its tab after the reload", function()
        setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Quickest")
        click("Reload data")
        t.eq(world.reloaded, true)
        t.eq(ForeverAHPlannerDB.ui.reopenPlans, "quickest")
        SlashCmdList.FOREVERAHPLANNER("plans") -- the reload closes it
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        t.eq(window.shown, false)
        local events = find("Frame", function(f) return f.events.PLAYER_LOGIN end)
        C_Timer.After = function() end -- timers wait (the 5 s fallback)
        events.scripts.OnEvent(events, "PLAYER_LOGIN") -- after the reload
        t.eq(window.shown, false, "not during login: the loading screen would close it")
        events.scripts.OnEvent(events, "LOADING_SCREEN_DISABLED")
        t.eq(window.shown, true)
        C_Timer.After = function(_, fn) fn() end
        t.truthy(find("FontString", function(f) return f.text and plain(f.text) == "Quickest gold" end))
        t.eq(ForeverAHPlannerDB.ui.reopenPlans, nil)
        -- From the step menu with the plan window closed: nothing to reopen.
        SlashCmdList.FOREVERAHPLANNER("plans")
        world.reloaded = nil
        menu("Reload data")
        t.eq(world.reloaded, true)
        t.eq(ForeverAHPlannerDB.ui.reopenPlans, nil)
    end)

    t.it("the Settings tab saves each setting, and new plans use them", function()
        local ns = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        clickSettings()
        local header = find("FontString", function(f) return f.text and plain(f.text):find("^Settings") end)
        t.truthy(header, "the Settings header")
        --- The control on the row labelled `label` (its EditBox or CheckButton).
        local function control(label)
            local fs = find("FontString", function(f) return f.text == label end)
            t.truthy(fs, "row " .. label)
            return find("EditBox", function(f) return f.parent == fs.parent end)
                or find("CheckButton", function(f) return f.parent == fs.parent end)
        end
        local minProfit = control("Minimum profit per step")
        t.eq(minProfit.text, "5", "5s by default")
        t.eq(control("Most gold to tie up").text, "0")
        t.eq(control("Play session").text, "60")
        t.eq(control("Blackwater round trip").text, "8")
        for _, label in ipairs({ "Travel to a Blackwater AH", "Craft at workstations", "Use items in your bank",
            "Use items in your bags" }) do
            t.eq(control(label).checked, true, label .. " on by default")
        end
        -- The plan tabs' frames are hidden here.
        t.eq(find("Button", function(f) return f.text == "Follow" end).shown, false)
        -- Typing a number and leaving the box saves it; Escape puts the saved one back.
        minProfit:SetFocus()
        minProfit:SetText("12")
        minProfit:ClearFocus()
        t.eq(ForeverAHPlannerDB.settings.minProfitCopper, 1200)
        local cap = control("Most gold to tie up")
        cap:SetFocus()
        cap:SetText("40")
        cap.scripts.OnEscapePressed(cap)
        t.eq(ForeverAHPlannerDB.settings.maxCapitalCopper, 0)
        t.eq(cap.text, "0")
        -- Check boxes save at once; the round trip dims while Blackwater is off.
        local travel = control("Travel to a Blackwater AH")
        travel:SetChecked(false)
        travel.scripts.OnClick(travel)
        t.eq(ForeverAHPlannerDB.settings.blackwater, false)
        for _, label in ipairs({ "Craft at workstations", "Use items in your bank", "Use items in your bags" }) do
            local box = control(label)
            box:SetChecked(false)
            box.scripts.OnClick(box)
        end
        t.eq({ ForeverAHPlannerDB.settings.stations, ForeverAHPlannerDB.settings.useBank,
            ForeverAHPlannerDB.settings.useBags }, { false, false, false })
        -- Back on a plan tab: plans were rebuilt without Blackwater.
        click("Deadline")
        t.eq(find("Button", function(f) return f.text == "Follow" end).shown, true)
        local result = ns.BuildPlans()
        t.eq(result.env.neutral, nil)
        t.eq(result.env.minProfit, 1200)
        t.eq(result.env.stations, false)
        for _, kind in ipairs({ "quickest", "most" }) do
            for _, s in ipairs(result.plans[kind].steps) do
                t.truthy(not (s.type == "travel" and s.where == "neutral"), kind .. " has no Blackwater trip")
            end
        end
        -- /fahp set takes the same settings.
        SlashCmdList.FOREVERAHPLANNER("set blackwater on")
        SlashCmdList.FOREVERAHPLANNER("set capital 25")
        SlashCmdList.FOREVERAHPLANNER("set minprofit 1")
        t.eq({ ForeverAHPlannerDB.settings.blackwater, ForeverAHPlannerDB.settings.maxCapitalCopper,
            ForeverAHPlannerDB.settings.minProfitCopper }, { true, 25 * 10000, 100 })
        clickSettings()
        t.eq(control("Travel to a Blackwater AH").checked, true)
        t.eq(control("Most gold to tie up").text, "25")
    end)

    t.it("Display settings: hide the addon's own chat messages, and each window's background opacity", function()
        local ns, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        clickSettings()
        local function rowControl(label, kind)
            local fs = find("FontString", function(f) return f.text == label end)
            t.truthy(fs, "row " .. label)
            return find(kind, function(f) return f.parent == fs.parent end)
        end
        local quiet = rowControl("Hide chat messages", "CheckButton")
        t.eq(quiet.checked, false, "off by default")
        local planSlider = rowControl("Plan window opacity", "Slider")
        local stepSlider = rowControl("Background", "Slider")
        t.truthy(planSlider and stepSlider, "a slider each")
        t.eq(plain(find("FontString", function(f) return f.parent == planSlider.parent and f.text == "100%" end).text),
            "100%")
        -- Hidden: what the addon says on its own; a /fahp command's replies still show.
        quiet:SetChecked(true)
        quiet.scripts.OnClick(quiet)
        t.eq(ForeverAHPlannerDB.ui.quietChat, true)
        local said = #chat
        click("Deadline")
        click("Follow")
        t.eq(#chat, said, "Following and Step 1 not said: " .. tostring(chat[#chat]))
        t.truthy(ns.StepPanel.Following(), "still followed")
        SlashCmdList.FOREVERAHPLANNER("step")
        t.truthy(chatHas(chat, "Step 1 of 8: Go to the Alliance AH"), "/fahp step still prints it")
        said = #chat
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW") -- step 1 done, AH recorded, step 2 announced: all quiet
        t.eq(#chat, said, tostring(chat[#chat]))
        openMenu()
        for _, e in ipairs(world.menu.entries) do
            t.truthy(not e.text:find("^Link"), "no Link item to chat (click or shift-click the item instead)")
        end
        SlashCmdList.FOREVERAHPLANNER("stop")
        t.truthy(chatHas(chat, "Stopped following"), "a command's reply shows")
        SlashCmdList.FOREVERAHPLANNER("set quiet off")
        t.eq(ForeverAHPlannerDB.ui.quietChat, nil)
        -- Hide all: nothing, not even a command's reply or a click's; its own switch still answers.
        clickSettings()
        local silent = rowControl("Hide all chat messages", "CheckButton")
        t.eq(silent.checked, false, "off by default")
        silent:SetChecked(true)
        silent.scripts.OnClick(silent)
        t.eq(ForeverAHPlannerDB.ui.silentChat, true)
        t.eq(quiet.parent.alpha, 0.45, "Hide chat messages dims: all is hidden")
        said = #chat
        SlashCmdList.FOREVERAHPLANNER("status")
        SlashCmdList.FOREVERAHPLANNER("set window 99")
        click("Deadline")
        click("Follow")
        t.eq(#chat, said, tostring(chat[#chat]))
        SlashCmdList.FOREVERAHPLANNER("set silent off")
        t.eq(#chat, said + 1)
        t.truthy(chat[#chat]:find("Chat messages shown"), chat[#chat])
        t.eq(ForeverAHPlannerDB.ui.silentChat, nil)
        SlashCmdList.FOREVERAHPLANNER("set silent on")
        t.truthy(chat[#chat]:find("All chat messages hidden"), chat[#chat])
        SlashCmdList.FOREVERAHPLANNER("debug") -- debug output shows anyway
        SlashCmdList.FOREVERAHPLANNER("status")
        t.truthy(#chat > said + 2, "with /fahp debug on, everything shows")
        SlashCmdList.FOREVERAHPLANNER("debug")
        SlashCmdList.FOREVERAHPLANNER("set silent off")
        SlashCmdList.FOREVERAHPLANNER("stop")
        -- The Settings tab scrolls: its rows sit on a scroll frame's child, as tall as they are.
        local scroll = find("ScrollFrame", function(f) return rawget(f, "widgets") ~= nil end)
        t.truthy(scroll, "the settings scroll frame")
        t.truthy(planSlider.parent.parent.parent == scroll, "slider, its row, the scroll child, the scroll frame")
        -- Opacity: the window's background textures, as the slider moves; saved account-wide.
        local plans = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        local step = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        rawset(plans, "Bg", CreateFrame("Texture"))
        rawset(plans, "InsetBg", CreateFrame("Texture"))
        t.eq(step.backdrop.alpha, 0, "no background, like the quest tracker's, until you ask for one")
        planSlider.scripts.OnValueChanged(planSlider, 60, true)
        t.eq(ForeverAHPlannerDB.ui.planOpacity, 60)
        t.eq({ plans.Bg.alpha, plans.InsetBg.alpha }, { 0.6, 0.6 })
        t.eq(rawget(plans, "alpha"), nil, "the window itself (text, buttons) stays solid")
        t.eq(step.backdrop.alpha, 0, "each window its own")
        SlashCmdList.FOREVERAHPLANNER("set stepopacity 35")
        t.eq({ ForeverAHPlannerDB.ui.stepBackdrop, step.backdrop.alpha }, { 35, 0.35 })
        SlashCmdList.FOREVERAHPLANNER("set stepopacity 120")
        t.truthy(chat[#chat]:find("between 0 and 100"), chat[#chat])
        SlashCmdList.FOREVERAHPLANNER("set planopacity 100")
        t.eq({ ForeverAHPlannerDB.ui.planOpacity, plans.Bg.alpha }, { nil, 1 })
    end)

    t.it("hidden chat messages: the data warning and the Shortest Path Forever notice wait", function()
        local ns, chat = setup(100 * 10000, { noTravel = true })
        t.eq(#chat, 1)
        ForeverAHPlannerDB.notices.spf = nil
        ns.SetQuietChat(true)
        fire("PLAYER_LOGIN")
        t.eq(#chat, 1, tostring(chat[#chat]))
        t.eq(ForeverAHPlannerDB.notices.spf, nil, "not marked said")
    end)

    --- The Settings tab's Travel times row: its status text and its link box.
    local function travelRow()
        local fs = find("FontString", function(f) return f.text == "Travel times" end)
        t.truthy(fs, "the Travel times row")
        local text = find("FontString", function(f) return f.parent == fs.parent and f ~= fs end)
        local link = find("EditBox", function(f) return f.parent == fs.parent end)
        return plain(text.text or ""), link
    end

    t.it("without Shortest Path Forever, says once where to get it, and shows the link in Settings", function()
        local ns, chat = setup(100 * 10000, { noTravel = true })
        t.eq(#chat, 1)
        t.truthy(chat[1]:find("Shortest Path Forever") and chat[1]:find("curseforge.com", 1, true), chat[1])
        fire("PLAYER_LOGIN") -- a relog: not again
        t.eq(#chat, 1)
        SlashCmdList.FOREVERAHPLANNER("status")
        t.truthy(chatHas(chat, "isn't installed"))
        SlashCmdList.FOREVERAHPLANNER("plans")
        clickSettings()
        local text, link = travelRow()
        t.truthy(text:find("Not installed"), text)
        t.eq({ link.shown ~= false, link.text }, { true, ns.Compat.TRAVEL_URL })
        -- Typing in the box puts the link back (it's there to copy).
        link.text = "oops"
        link.scripts.OnTextChanged(link, true)
        t.eq(link.text, ns.Compat.TRAVEL_URL)
        -- Plans count the settings' round trip.
        local most = ns.BuildPlans().plans.most
        for _, s in ipairs(most.steps) do
            t.truthy(not s.estimated, "no estimates without it")
        end
    end)

    t.it("records each auction house as it opens, and plans time trips from where you stand", function()
        local ns, chat = setup(100 * 10000)
        t.eq(#chat, 0)
        world.mapNames = { [1453] = "Stormwind City", [1446] = "Tanaris" }
        -- Seconds by destination map: Stormwind 15 min from you, Gadgetzan 1, 10 between them.
        world.seconds = function(fromMap, _, _, toMap)
            if fromMap == "player" then
                return toMap == 1453 and 900 or 60
            end
            return 600
        end
        world.pos = { map = 1446, x = 0.52, y = 0.28 }
        world.npc = "goblin"
        fire("AUCTION_HOUSE_SHOW")
        t.truthy(chatHas(chat, "Recorded the Blackwater AH in Tanaris, for travel times"), chat[#chat])
        fire("AUCTION_HOUSE_CLOSED")
        world.pos = { map = 1453, x = 0.61, y = 0.70 }
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        t.truthy(chatHas(chat, "Recorded the Alliance AH in Stormwind City"))
        fire("AUCTION_HOUSE_CLOSED")
        local said = #chat
        fire("AUCTION_HOUSE_SHOW") -- the same one again: nothing new
        t.eq(#chat, said)
        fire("AUCTION_HOUSE_CLOSED")
        t.eq(#ForeverAHPlannerDB.places.ah, 2)
        -- The fixture's Deadline buys at home to sell at Blackwater: Stormwind, then Gadgetzan.
        world.pos = { map = 1446, x = 0.5, y = 0.3 }
        local most = ns.BuildPlans(true).plans.most
        local trips = {}
        for _, s in ipairs(most.steps) do
            if s.type == "travel" then
                trips[#trips + 1] = string.format("%s %s %d", s.where, s.place, s.minutes)
                t.eq(s.estimated, true)
            end
        end
        t.eq(trips, { "own Stormwind City 15", "neutral Tanaris 10" })
        SlashCmdList.FOREVERAHPLANNER("plans chat")
        t.truthy(chatHas(chat, "Go to the Alliance AH in Stormwind City  %(about 15 min%)"))
        t.truthy(chatHas(chat, "Go to the Blackwater AH in Tanaris  %(about 10 min%)"))
        -- Between the two AHs it's asked once; a rebuild asks only from where you stand.
        local asked = world.estimates
        ns.BuildPlans(true)
        t.eq(world.estimates - asked, 2)
        SlashCmdList.FOREVERAHPLANNER("status")
        t.truthy(chatHas(chat, "AHs recorded: Tanaris %(Blackwater%), Stormwind City %(Alliance%)"))
        SlashCmdList.FOREVERAHPLANNER("plans")
        clickSettings()
        local text, link = travelRow()
        t.truthy(text:find("Shortest Path Forever 1.54.2"), text)
        t.eq(link.shown, false)
    end)

    t.it("every button in both windows has a hover description, except the self-explanatory ones", function()
        setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow") -- the step panel's buttons, and Follow as Stop
        clickRow(3) -- and an open step's
        -- Left without one at the user's request (3 Dec 2026).
        local exempt = { Quickest = true, Deadline = true, Investments = true, Leveling = true,
            }
        local count = 0
        for _, f in ipairs(frames) do
            if exempt[rawget(f, "text") or ""] then
                t.eq(f.scripts.OnEnter, nil, "no hover description: " .. f.text)
            elseif f.kind == "Button" or f.kind == "EditBox" then
                local label = tostring(rawget(f, "text") or rawget(f, "name") or "?")
                t.truthy(f.scripts.OnEnter, "no hover description: " .. label)
                GameTooltip.lines = {}
                f.scripts.OnEnter(f)
                -- Plan rows: their item tooltips are covered elsewhere. Hidden fact hovers say nothing.
                if not rawget(f, "num") and (f.shown or not rawget(f, "lines")) then
                    t.truthy(#GameTooltip.lines >= 2, "empty hover description: " .. label)
                end
                count = count + 1
            end
        end
        t.truthy(count >= 15, "buttons checked: " .. count)
        local stop = find("Button", function(f) return f.text == "Stop" and f.parent
            and f.parent.name == "ForeverAHPlannerPlans" end)
        stop.scripts.OnEnter(stop)
        t.eq(GameTooltip.lines[1], "Stop")
        t.truthy(GameTooltip.lines[2]:find("Stop following this plan"))
    end)

    t.it("checks only steps at the house you're at", function()
        setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        click("Done") -- step 1, the trip to the Alliance AH
        world.npc = "goblin"
        fire("AUCTION_HOUSE_SHOW")
        t.truthy(panelText():find("This step is at the Alliance AH; you're at the Blackwater AH"), panelText())
    end)

    t.it("warns once when the auction house stops answering", function()
        local _, chat = setup(100 * 10000)
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        fire("AUCTION_HOUSE_THROTTLED_MESSAGE_SENT") -- C_Timer stub runs the check at once
        fire("AUCTION_HOUSE_THROTTLED_MESSAGE_SENT")
        local n = 0
        for _, line in ipairs(chat) do
            if line:find("hasn't answered a search") then
                n = n + 1
            end
        end
        t.eq(n, 1)
    end)

    t.it("at the AH without a plan, the panel says how to start one", function()
        setup(100 * 10000)
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        t.truthy(panelText():find("No plan being followed\nOpen /fahp plans, pick a plan and press Follow%."),
            panelText())
    end)

    t.it("the plan window's Follow turns into Stop for the plan being followed", function()
        local _, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        local stop = find("Button", function(f) return f.text == "Stop" and f.parent == window end)
        t.truthy(stop, "button reads Stop")
        t.truthy(find("FontString", function(f) return f.text and f.text:find("following: 0 of 8 done") end))
        click("Quickest") -- another plan's tab offers Follow (replacing the current one)
        t.truthy(find("Button", function(f) return f.text == "Follow" end))
        click("Deadline")
        stop.scripts.OnClick(stop)
        t.eq(ForeverAHPlannerDB.chars["Tester-"].run, nil)
        t.eq(stop.text, "Follow")
        t.truthy(chat[#chat]:find("Stopped following"))
    end)

    t.it("step and stop commands without a plan", function()
        local _, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("step")
        t.truthy(chat[#chat]:find("No plan being followed%. Open /fahp plans, pick a plan and press Follow%."), chat[#chat])
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        SlashCmdList.FOREVERAHPLANNER("stop")
        t.eq(ForeverAHPlannerDB.chars["Tester-"].run, nil)
        SlashCmdList.FOREVERAHPLANNER("debug")
        t.truthy(chat[#chat]:find("Debug output on"))
    end)

    t.it("fills in settings added after the saved copy was made", function()
        setup(0)
        ForeverAHPlannerDB.settings.windowDays = nil
        local events = eventFrame()
        events.scripts.OnEvent(events, "ADDON_LOADED", "ForeverAHPlanner")
        t.eq(ForeverAHPlannerDB.settings.windowDays, 3)
    end)

    --- Timers that wait: C_Timer.After queues, and flush() runs them in order (those under
    --- `below` seconds; later ones stay queued). Returns the setup's ns, chat.
    local timers
    local function queuedTimers()
        timers = {}
        C_Timer = { After = function(seconds, fn) timers[#timers + 1] = { seconds, fn } end }
    end
    local function flush(below)
        local ran = true
        while ran do
            ran = false
            for i, tm in ipairs(timers) do
                if tm[1] < (below or math.huge) then
                    table.remove(timers, i)
                    tm[2]()
                    ran = true
                    break
                end
            end
        end
    end

    local MAGEWEAVE = "|cffffffff|Hitem:4338::::::::60:::::::::|h[Mageweave Cloth]|h|r"
    local LINEN = "|cffffffff|Hitem:2589::::::::60:::::::::|h[Linen Cloth]|h|r"

    t.it("scans the open auction house and plans with the scan", function()
        local ns, chat = setup(100 * 10000)
        queuedTimers()
        SlashCmdList.FOREVERAHPLANNER("scan")
        t.truthy(chatHas(chat, "Open an auction house first"), "needs the AH open")
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        world.replicate = {
            { itemId = 4338, qty = 20, buyout = 20 * 500, link = MAGEWEAVE },
            { itemId = 4338, qty = 10, buyout = 10 * 700, link = MAGEWEAVE, slow = true },
            { itemId = 2589, qty = 5, buyout = 0, link = LINEN }, -- bid only
            { itemId = 404, qty = 1, buyout = 100, link = nil }, -- an item that doesn't exist
        }
        SlashCmdList.FOREVERAHPLANNER("scan")
        t.eq(world.scans, 1)
        t.truthy(chatHas(chat, "Scanning the Alliance AH%. Keep the auction window open"))
        t.eq(ns.StepPanel.View().head, "Scanning the Alliance AH")
        t.eq(ns.StepPanel.View().progress.text, "Waiting for the auction list")
        fire("REPLICATE_ITEM_LIST_UPDATE")
        flush(ns.Scanner.TIMEOUT)
        t.truthy(chatHas(chat, "Scanned the Alliance AH: 3 auctions of 2 items %(1 unreadable, left out%)%. Plans use"),
            chat[#chat])
        local scan = ForeverAHPlannerDB.scans["normal-alliance"]
        t.eq({ scan.auctions, scan.items }, { 3, 2 })
        local result = ns.BuildPlans()
        t.eq(result.footer, "Data 10m old, 9 days of history  |  AH scanned 0m ago  |  gold 100g")
        local view = ns.Market.View(ns.DataFile.FieldIndex(FAHP_Data), result.env.own, "4338")
        t.eq({ view.min, view.qty, view.p25 }, { 500, 30, 500 })
        t.eq(ns.Market.View(ns.DataFile.FieldIndex(FAHP_Data), result.env.own, "2589").qty, 0, "only bids now")
        t.eq(ns.MarketDataAt(), GetServerTime())
        flush() -- the timeout after the answer does nothing
        t.truthy(not chatHas(chat, "didn't answer"))
        SlashCmdList.FOREVERAHPLANNER("scan")
        t.truthy(chatHas(chat, "one full scan per 15 minutes: next in 15:00"))
        t.eq(world.scans, 1)
        SlashCmdList.FOREVERAHPLANNER("status")
        t.truthy(chatHas(chat, "AH scans in use: normal%-alliance 0m ago %(2 items%)"))
    end)

    t.it("a scan suggests a replan; skipped buys come back after a scan of their house", function()
        local ns, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        t.truthy(not panelText():find("Replan suggested"), panelText())
        ForeverAHPlannerDB.chars["Tester-"].skipped = { ["4338@own"] = GetServerTime() - 1,
            ["2589@neutral"] = GetServerTime() - 1 }
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        world.replicate = { { itemId = 4338, qty = 20, buyout = 20 * 500, link = MAGEWEAVE } }
        queuedTimers()
        SlashCmdList.FOREVERAHPLANNER("scan")
        fire("REPLICATE_ITEM_LIST_UPDATE")
        flush(ns.Scanner.TIMEOUT)
        t.truthy(chatHas(chat, "Menu > Replan to update yours"), chat[#chat])
        t.truthy(panelText():find("Replan suggested: new market data since this plan was made"), panelText())
        ns.BuildPlans(true)
        local skipped = ForeverAHPlannerDB.chars["Tester-"].skipped
        t.eq(skipped["4338@own"], nil, "scanned since: the skip is over")
        t.truthy(skipped["2589@neutral"], "Blackwater wasn't scanned: still skipped")
    end)

    t.it("the first build shows only the tabs, a centered spinner and the buttons", function()
        local ns = setup(100 * 10000)
        queuedTimers()
        ns.SLICE_MS = -1 -- every pause gives the frame back
        SlashCmdList.FOREVERAHPLANNER("plans")
        t.eq(ns.PlansBuilding(), true, "still building")
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        local spinner = find("Frame", function(f)
            return rawget(f, "template") == "SpinnerTemplate" and f.parent == window
        end)
        t.eq({ spinner.shown, spinner.note.shown }, { true, true }, "the spinner, and what plans are built from")
        t.truthy(find("FontString", function(f) return f.text and plain(f.text):find("building your plans$") end),
            "the header names the tab")
        t.eq({ window.input.shown, window.risk.shown, window.statsPanel.shown, window.columns.shown, window.scroll.shown },
            { false, false, false, false, false }, "nothing empty is drawn")
        flush()
        t.eq(ns.PlansBuilding(), false)
        t.eq({ spinner.shown, window.input.shown, window.statsPanel.shown, window.columns.shown, window.scroll.shown },
            { false, true, true, true, true }, "the plan, once built")
        ns.SLICE_MS = 8
    end)

    t.it("Replan builds a slice per frame behind a spinner, then shows the plans", function()
        local ns, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        local before = #planRows()
        queuedTimers()
        ns.SLICE_MS = -1 -- every pause gives the frame back
        click("Replan")
        t.eq(ns.PlansBuilding(), true, "still building after the click")
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        local spinner = find("Frame", function(f)
            return rawget(f, "template") == "SpinnerTemplate" and f.parent == window
        end)
        t.eq(spinner.shown, true, "the spinner turns")
        local replan = find("Button", function(f) return f.text == "Replan" end)
        local follow = find("Button", function(f) return f.text == "Follow" end)
        t.eq({ replan.enabled, follow.enabled }, { false, false }, "Replan and Follow wait")
        click("Replan") -- ignored while building (the button is off in game)
        flush()
        t.eq(ns.PlansBuilding(), false)
        t.eq(spinner.shown, false)
        t.eq({ replan.enabled, follow.enabled }, { true, true })
        t.eq(#planRows(), before, "the plans are back")
        -- The step panel's Replan too: the followed plan switches once they're in.
        click("Follow")
        local old = ForeverAHPlannerDB.chars["Tester-"].run
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        local panelSpinner = find("Frame", function(f)
            return rawget(f, "template") == "SpinnerTemplate" and f.parent == panel
        end)
        local done = find("Button", function(f) return f.text == "Done" end)
        t.eq({ panelSpinner.shown, done.enabled }, { false, true })
        menu("Replan")
        t.eq(menu("Replan").enabled, false, "greyed while building")
        t.eq({ panelSpinner.shown, done.enabled }, { true, false }, "the panel's spinner; its buttons wait")
        local words = {}
        for _, f in ipairs(frames) do
            if rawget(f, "text") == "Planning..." then
                words[#words + 1] = f
            end
        end
        t.eq(#words, 2, "both spinners say the same word")
        flush()
        t.eq({ panelSpinner.shown, done.enabled }, { false, true }, "back once built")
        t.truthy(ForeverAHPlannerDB.chars["Tester-"].run ~= old, "replaced once built")
        t.truthy(chatHas(chat, "Plan updated"))
        ns.SLICE_MS = 8
    end)

    t.it("a scan takes the step panel over, then gives back the step you were on", function()
        local ns, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW") -- step 1, the trip, done
        clickRow(3) -- open the step after the current one
        local before = ns.StepPanel.Title()
        local head = ns.StepPanel.View().head
        world.replicate = {
            { itemId = 4338, qty = 20, buyout = 20 * 500, link = MAGEWEAVE },
            { itemId = 4338, qty = 10, buyout = 10 * 700, link = MAGEWEAVE, slow = true },
        }
        queuedTimers()
        menu("Scan the AH")
        local v = ns.StepPanel.View()
        t.eq({ v.head, v.sub, v.progress.text }, { "Scanning the Alliance AH", "Keep the auction window open",
            "Waiting for the auction list" })
        t.truthy(plain(v.body[#v.body]):find("^Step 2 comes back when the scan is done%."), v.body[#v.body])
        t.truthy(panelText():find("Scanning the Alliance AH"), panelText())
        t.truthy(ns.StepPanel.Title():find(" %- scanning$"), ns.StepPanel.Title())
        local done = find("Button", function(f) return f.text == "Done" end)
        local row = find("Button", function(f) return rawget(f, "isNextRow") and f.shown end)
        t.eq({ done.enabled, row.enabled }, { false, false }, "the hidden step's buttons are off, and the rows")
        -- Midway (the test client answers at once, so fake the readout): reading, then loading.
        local progress = ns.Scanner.Progress
        ns.Scanner.Progress = function()
            return { label = "Alliance AH", state = "reading", n = 10000, read = 2500, found = 2490, pending = 10 }
        end
        v = ns.StepPanel.View()
        t.eq({ v.progress.text, v.progress.done, v.progress.total, v.figures[1][2], v.figures[2][2], v.figures[3][2] },
            { "Read 2500 of 10000", 2500, 10000, "10000", "25%", "-" })
        ns.Scanner.Progress = function()
            return { label = "Alliance AH", state = "loading", n = 10000, read = 10000, found = 9990, pending = 4 }
        end
        v = ns.StepPanel.View()
        t.eq({ v.progress.text, v.progress.done, v.figures[3][2] }, { "Loading 4 items", 9996, "4" })
        ns.Scanner.Progress = progress
        fire("REPLICATE_ITEM_LIST_UPDATE")
        flush(ns.Scanner.TIMEOUT)
        t.truthy(chatHas(chat, "Scanned the Alliance AH"))
        t.eq({ ns.StepPanel.Title(), ns.StepPanel.View().head }, { before, head }, "the current step is back")
        t.eq({ done.enabled, openStep(ns) }, { true, 3 }, "and the open one")
        -- A closed panel opens for the scan and closes after, still closed by your choice.
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        ns.StepPanel.ToggleShown()
        t.eq(panel.shown, false)
        ForeverAHPlannerDB.scanAt = nil -- 15 minutes later
        SlashCmdList.FOREVERAHPLANNER("scan")
        t.eq(panel.shown, true, "opened for the scan")
        fire("AUCTION_HOUSE_CLOSED")
        t.eq(panel.shown, false, "closed again when it ended")
        t.eq(ForeverAHPlannerDB.ui.stepHidden, true)
    end)

    t.it("a scan waits for the AH's queue, stops when the window closes, and times out", function()
        local ns, chat = setup(100 * 10000)
        queuedTimers()
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        world.throttled = true
        SlashCmdList.FOREVERAHPLANNER("scan")
        t.eq(world.scans, nil, "not sent while the queue is busy")
        t.eq(ns.StepPanel.View().progress.text, "Waiting for the auction house")
        world.throttled = false
        fire("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
        t.eq(world.scans, 1)
        fire("AUCTION_HOUSE_CLOSED")
        t.truthy(chatHas(chat, "Scan stopped: the auction window closed"))
        t.eq(ns.Scanner.Busy(), false)
        ForeverAHPlannerDB.scanAt = nil -- 15 minutes later
        fire("AUCTION_HOUSE_SHOW")
        SlashCmdList.FOREVERAHPLANNER("scan")
        flush() -- no answer
        t.truthy(chatHas(chat, "didn't answer the scan in 90 s"))
        t.eq(ForeverAHPlannerDB.scans["normal-alliance"], nil)
    end)

    t.it("Blackwater scans are saved for the Blackwater house; the menu scans", function()
        local ns, chat = setup(100 * 10000)
        world.npc = "goblin"
        fire("AUCTION_HOUSE_SHOW")
        local entry
        for _, e in ipairs(ns.StepPanel.MenuItems()) do
            if e.text == "Scan the AH" then
                entry = e
            end
        end
        t.eq(entry.enabled, true)
        world.replicate = { { itemId = 2589, qty = 10, buyout = 10 * 30, link = LINEN } }
        queuedTimers()
        entry.onClick()
        fire("REPLICATE_ITEM_LIST_UPDATE")
        flush(ns.Scanner.TIMEOUT)
        t.truthy(chatHas(chat, "Scanned the Blackwater AH: 1 auctions of 1 items"))
        t.truthy(ForeverAHPlannerDB.scans["normal-blackwater"])
        t.truthy(ns.BuildPlans().footer:find("Blackwater scanned"))
        local stale = ForeverAHPlannerDB.scans["normal-blackwater"]
        stale.at = FAHP_Data.houses["normal-blackwater"].snapshotAt -- older than the file
        local events = eventFrame()
        events.scripts.OnEvent(events, "PLAYER_LOGIN")
        t.eq(ForeverAHPlannerDB.scans["normal-blackwater"], nil, "pruned at login")
    end)

    t.it("the step panel's icon shows the step's item in the auction window", function()
        local ns, chat = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        local buy
        for _, st in ipairs(run.steps) do
            if st.type == "buy" and st.key == "4338" then
                buy = st
            end
        end
        ns.StepPanel.ShowStep(buy.index)
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        local icon = panel.other.icon -- open under the current step
        icon.scripts.OnClick(icon)
        t.truthy(chatHas(chat, "Open an auction window first"), "nothing to show it in")
        t.eq(world.shown, nil)
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        ns.StepPanel.ShowStep(buy.index)
        icon.scripts.OnClick(icon)
        t.eq(world.shown, { browse = { itemID = 4338, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } })
        icon.scripts.OnEnter(icon)
        local tip = plain(table.concat(GameTooltip.lines, " "))
        t.truthy(tip:find("Click: show its listings") and not tip:find("Shift%-click"), tip)
        -- Shift-click links it instead (11 Dec 2026: the icon only ever showed listings): at the AH,
        -- into its search box; typing in chat, into chat.
        world.shown, world.searchText, world.shift = nil, nil, true
        AuctionHouseFrame.IsShown = function() return true end
        icon.scripts.OnClick(icon)
        t.eq({ world.searchText, world.shown }, { "Mageweave Cloth", nil })
        world.typing, world.inserted = true, nil
        icon.scripts.OnClick(icon)
        t.truthy(world.inserted and world.inserted:find("|Hitem:4338", 1, true), tostring(world.inserted))
        world.typing, world.shift, world.searchText = false, false, nil
        -- Key info not loaded yet: shown once it arrives.
        world.shown, world.keyInfoMissing = nil, true
        icon.scripts.OnClick(icon)
        t.eq(world.shown, nil)
        world.keyInfoMissing = nil
        fire("ITEM_KEY_ITEM_INFO_RECEIVED", 4338)
        t.truthy(world.shown and world.shown.browse, "shown when the key info arrived")
        -- An item with variants (a random suffix) is searched by name instead.
        world.shown = nil
        buy.key = "4338:1.2"
        icon.scripts.OnClick(icon)
        t.eq(world.shown, { search = "Mageweave Cloth" })
        t.truthy(not chatHas(chat, "click the item's icon on the step panel"), "the icon's tooltip says it")
    end)

    t.it("clicking the item name links it where a shift-click would; shift-click on a plan row too", function()
        local ns = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Follow")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        local buy
        for _, st in ipairs(run.steps) do
            if st.type == "buy" and st.key == "4338" then
                buy = st
            end
        end
        ns.StepPanel.ShowStep(buy.index)
        local panel = find("Frame", function(f) return f.name == "ForeverAHPlannerStep" end)
        local card = panel.other -- open under the current step
        t.truthy(card.head.text:find("|Hitem:4338", 1, true), "the headline holds the item's link")
        -- In game the headline's hyperlink never got the click (11 Dec 2026): a button over the
        -- headline links the step's item, plain click or Shift.
        local headButton = card.headButton
        world.typing, world.inserted = true, nil
        headButton.scripts.OnClick(headButton)
        t.truthy(world.inserted and world.inserted:find("|Hitem:4338", 1, true), tostring(world.inserted))
        headButton.scripts.OnEnter(headButton)
        t.truthy(plain(table.concat(GameTooltip.lines, " ")):find("Click: link it"))
        world.typing = false
        AuctionHouseFrame.IsShown = function() return false end -- away from the AH
        headButton.scripts.OnClick(headButton)
        t.truthy(world.chatOpened:find("|Hitem:4338", 1, true), "no box to take it: chat opens with it")
        -- A collapsed row: Shift-click links its item too, and doesn't open it.
        ns.StepPanel.ShowStep(1)
        world.typing, world.inserted, world.shift = true, nil, true
        clickRow(buy.index)
        t.truthy(world.inserted and world.inserted:find("|Hitem:4338", 1, true), tostring(world.inserted))
        t.eq(openStep(ns), nil)
        world.shift = false
        -- Plan window: shift-click a row links its item; a plain click still opens the step.
        local row = rowWith(planRows(), "Mageweave").row
        world.typing, world.inserted, world.shift = true, nil, true
        row.scripts.OnClick(row)
        t.truthy(world.inserted and world.inserted:find("|Hitem:4338", 1, true), tostring(world.inserted))
        world.shift = false
        row.scripts.OnEnter(row)
        -- No click hints in the row's tooltip (the user, 13 Dec 2026: people know them).
        local tip = plain(table.concat(GameTooltip.lines, " "))
        t.truthy(not (tip:find("Shift%-click") or tip:find("Click: show it")), tip)
    end)

    t.it("shows each item's risk in the plan rows, their tooltips and the step panel", function()
        local ns = setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        local row = rowWith(planRows(), "Mageweave").row
        local level = plain(row.risk.text)
        t.truthy(level == "low" or level == "medium" or level == "high", level)
        row.scripts.OnEnter(row)
        local tip = plain(table.concat(GameTooltip.lines, "\n"))
        t.truthy(tip:find("Risk: " .. level .. ", "), tip)
        click("Follow")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        for _, st in ipairs(run.steps) do
            if st.type == "buy" and st.key == "4338" then
                ns.StepPanel.ShowStep(st.index)
            end
        end
        t.truthy(panelText():find("Risk " .. level .. ", "), panelText())
        -- A recipe or reagent says whose risk it is: the crafting it's for (9 Dec 2026).
        local risk = { level = "high", amount = 107700, why = { "prices vary about 49% from day to day" } }
        t.eq(plain(ns.Style.RiskLine(risk, { type = "train" })),
            "Risk of the crafting it pays for: high, 10g 77s: prices vary about 49% from day to day.")
        t.truthy(plain(ns.Style.RiskLine(risk, { type = "buy", teaches = 2330 })):find("^Risk of the crafting it pays for"))
        t.truthy(plain(ns.Style.RiskLine(risk, { type = "buy", reagent = true })):find("^Risk of the craft it's for"))
        t.truthy(plain(ns.Style.RiskLine(risk, { type = "vendorbuy" })):find("^Risk of the craft it's for"))
        t.truthy(plain(ns.Style.RiskLine(risk, { type = "post" })):find("^Risk: high"))
        -- With 1 day of history, new plans say "learning" (a followed plan keeps what it had).
        ns.StepPanel.Stop()
        FAHP_Data.historyDays = 1
        ns.PlanWindow.Refresh(true)
        t.eq(plain(rowWith(planRows(), "Mageweave").row.risk.text), "learning")
    end)

    t.it("detects bags, bank, mailbox, professions, recipes and transmute cooldowns", function()
        local ns, chat = setup(100 * 10000)
        local function item(id, count, bound)
            return { itemID = id, stackCount = count, isBound = bound == true,
                hyperlink = "|cffffffff|Hitem:" .. id .. "::::::::60:::::::::|h[x]|h|r" }
        end
        world.containers[0] = { item(4338, 20), item(15226, 1) }
        world.containers[5] = { item(2589, 100) } -- the reagent bag
        fire("BAG_UPDATE_DELAYED")
        local state = ns.CharState()
        t.eq(state.bags.items["4338"], { n = 20, b = 0, c = 7 })
        t.eq(state.bags.items["2589"].n, 100)
        -- The bank is read only while it is open; its tabs are bags 6 to 14.
        world.containers[6] = { item(4338, 40) }
        t.eq(state.bank, nil)
        fire("BANKFRAME_OPENED")
        t.eq(state.bank.items["4338"].n, 40)
        fire("BANKFRAME_CLOSED")
        fire("BAG_UPDATE_DELAYED")
        t.eq(state.bank.items["4338"].n, 40, "the last reading stays when the bank closes")
        -- The mailbox: an AH purchase and a sale's gold; a COD mail is left out.
        world.inbox = { { items = { { 12359, 5 } } }, { money = 25000 }, { cod = 500, items = { { 12363, 1 } } } }
        fire("MAIL_INBOX_UPDATE")
        t.eq(state.mail, nil, "only while the mailbox is open")
        fire("MAIL_SHOW")
        fire("MAIL_INBOX_UPDATE")
        t.eq({ state.mail.items["12359"].n, state.mail.items["12363"], state.mail.money }, { 5, nil, 25000 })
        fire("MAIL_CLOSED")
        -- No First Aid: its slot comes back nil, and cooking after it must still be read.
        world.professions = { indices = { 1, 2, nil, nil, 3 }, { "Alchemy", 280, 300, 171 },
            { "Herbalism", 300, 300, 182 }, { "Cooking", 75, 150, 185 } }
        fire("SKILL_LINES_CHANGED")
        ForeverAHPlannerDB.chars["Alt-"] = { gold = 300000, goldAt = FAHP_Data.generatedAt }
        SlashCmdList.FOREVERAHPLANNER("status")
        t.truthy(chatHas(chat, "Held: bags 121 %(3 kinds%); bank 40 %(1 kind%), 0m ago; mailbox 5 items and 2g 50s, 0m ago%."),
            "held summary")
        t.truthy(chatHas(chat, "Trade goods and consumables: 3 kinds, worth about"), "the green isn't for sale")
        -- Away from the bank, the game still counts it: 15 taken out while the addon was off.
        world.containers[6] = { item(4338, 25) }
        SlashCmdList.FOREVERAHPLANNER("status")
        t.truthy(chatHas(chat, "bank 25 %(1 kind%)"), "bank counted away from the bank")
        world.containers[6] = { item(4338, 40) } -- put back
        t.truthy(chatHas(chat, "Professions: Alchemy 280/300, Herbalism 300/300, Cooking 75/150%."))
        t.truthy(chatHas(chat, "Alchemy recipes: open its window once so plans know them%."))
        t.truthy(not chatHas(chat, "Herbalism recipes"), "gathering has no recipes")
        t.truthy(chatHas(chat, "Gold on your other characters: Alt 30g %(10m ago%)%."))
        -- Opening Alchemy reads its recipes and the transmute's cooldown.
        world.trade = { skillLine = 171, name = "Alchemy", rank = 280, max = 300,
            recipes = { [17187] = true, [99999] = true, [3931] = false } }
        world.recipeCooldowns[17187] = 3600
        fire("TRADE_SKILL_SHOW")
        t.eq(state.recipes["171"].ids, { 17187, 99999 })
        t.eq(state.cooldowns[17187], FAHP_Data.generatedAt + 600 + 3600)
        SlashCmdList.FOREVERAHPLANNER("recipes")
        t.truthy(chatHas(chat, "Alchemy %(skill 280/300, 2 known, read 0m ago%): Transmute: Arcanite%. 1 not in the"
            .. " data file%."))
        t.truthy(chatHas(chat, "Cooldowns: Transmute: Arcanite in 1h 0m%."))
        -- Casting it restarts the 47 h cooldown.
        fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 17187)
        t.eq(state.cooldowns[17187], FAHP_Data.generatedAt + 600 + 169200)
        fire("UNIT_SPELLCAST_SUCCEEDED", "party1", "cast", 17187)
        -- Cast with the addon off: the spell API's cooldown is read when it's used, no window open.
        world.spellCooldowns[17187] = 100000
        SlashCmdList.FOREVERAHPLANNER("recipes")
        t.eq(state.cooldowns[17187], FAHP_Data.generatedAt + 600 + 100000)
        t.truthy(chatHas(chat, "Cooldowns: Transmute: Arcanite in 1d 3h%."))
        -- Someone else's profession (a linked one) isn't yours: not read.
        world.trade = { skillLine = 171, name = "Alchemy", linked = true, recipes = { [17187] = true } }
        fire("TRADE_SKILL_LIST_UPDATE")
        t.eq(state.recipes["171"].ids, { 17187, 99999 })
        SlashCmdList.FOREVERAHPLANNER("held")
        t.truthy(chatHas(chat, "60 x .*Mageweave Cloth.*: .*%(bags 20, bank 40%)"), "held items with where they are")
        t.truthy(chatHas(chat, "1 other kind held that plans won't sell as they are"))
        local before = #chat
        SlashCmdList.FOREVERAHPLANNER("held mage")
        t.eq(#chat, before + 1, "a name filter lists only the matches")
        t.truthy(plain(chat[#chat]):find("60 x .*Mageweave"))
    end)

    t.it("reads known recipes from the game, no profession window opened", function()
        local _, chat = setup(100 * 10000)
        world.professions = { indices = { 1 }, { "Alchemy", 280, 300, 171 } }
        IsPlayerSpell = function(id) return id == 17187 end
        world.spellCooldowns[17187] = 3600
        SlashCmdList.FOREVERAHPLANNER("recipes")
        local state = ForeverAHPlannerDB.chars["Tester-"]
        t.eq(state.recipes["171"].ids, { 17187 })
        t.eq(state.cooldowns[17187], FAHP_Data.generatedAt + 600 + 3600)
        t.truthy(chatHas(chat, "Alchemy %(skill 280/300, 1 known, read 0m ago%): Transmute: Arcanite%."))
        SlashCmdList.FOREVERAHPLANNER("status")
        t.truthy(chatHas(chat, "Alchemy recipes: 1 known %(1 in the data file%), read 0m ago%."))
        t.truthy(not chatHas(chat, "open its window once"))
    end)

    t.it("rebuilds plans only for bag, gold and skill events that change something plans use", function()
        local ns = setup(100 * 10000)
        local function item(id, count)
            return { itemID = id, stackCount = count, isBound = false,
                hyperlink = "|cffffffff|Hitem:" .. id .. "::::::::60:::::::::|h[x]|h|r" }
        end
        world.containers[0] = { item(4338, 20) }
        world.professions = { indices = { 1 }, { "Alchemy", 280, 300, 171 } }
        fire("BAG_UPDATE_DELAYED")
        fire("SKILL_LINES_CHANGED")
        local v = ns.Detect.version
        world.containers[0] = { item(4338, 6), item(4338, 14) } -- a split
        fire("BAG_UPDATE_DELAYED")
        fire("SKILL_LINES_CHANGED") -- a weapon skill-up
        fire("PLAYER_MONEY") -- gold is in the plan cache key itself
        t.eq(ns.Detect.version, v, "nothing plans use changed")
        world.containers[0] = { item(4338, 19) }
        fire("BAG_UPDATE_DELAYED")
        t.eq(ns.Detect.version, v + 1, "one used")
        world.professions[1][2] = 281
        fire("SKILL_LINES_CHANGED")
        t.eq(ns.Detect.version, v + 2, "an Alchemy skill-up")
        world.professions[1][2] = 282
        ns.Detect.ReadFromGame() -- read before the event: still counts
        fire("SKILL_LINES_CHANGED")
        t.truthy(ns.Detect.version > v + 2, "a skill-up read while planning")
        -- The mailbox: opening it, reading it unchanged and closing it don't count; taking an item does.
        world.inbox = { { items = { { 12359, 5 } } } }
        fire("MAIL_SHOW")
        fire("MAIL_INBOX_UPDATE")
        v = ns.Detect.version
        fire("MAIL_CLOSED")
        fire("MAIL_SHOW")
        fire("MAIL_INBOX_UPDATE")
        fire("MAIL_INBOX_UPDATE")
        t.eq(ns.Detect.version, v, "the mailbox opened again, nothing taken")
        world.inbox = {}
        fire("MAIL_INBOX_UPDATE")
        t.eq(ns.Detect.version, v + 1, "an item taken")
        fire("MAIL_CLOSED")
        -- The bank: the same.
        world.containers[6] = { item(2589, 40) }
        fire("BANKFRAME_OPENED")
        fire("BANKFRAME_CLOSED")
        v = ns.Detect.version
        fire("BANKFRAME_OPENED")
        fire("PLAYERBANKSLOTS_CHANGED")
        fire("BAG_UPDATE_DELAYED")
        fire("BANKFRAME_CLOSED")
        t.eq(ns.Detect.version, v, "the bank opened again, nothing moved")
        fire("BANKFRAME_OPENED")
        world.containers[6] = { item(2589, 30) }
        fire("PLAYERBANKSLOTS_CHANGED")
        t.eq(ns.Detect.version, v + 1, "a withdrawal")
    end)

    t.it("counts the bank after login without visiting it: every item in the data file", function()
        local ns = setup(100 * 10000)
        -- Deposited while the addon was off: not a reagent, never in a bank reading.
        world.containers[6] = { { itemID = 4338, stackCount = 40, isBound = false,
            hyperlink = "|cffffffff|Hitem:4338::::::::60:::::::::|h[x]|h|r" } }
        ns.Detect.SWEEP_PER_FRAME = 2 -- several frames (the C_Timer stub runs each at once)
        local before = ns.Detect.version
        ns.Detect.SweepBank()
        t.eq(ForeverAHPlannerDB.chars["Tester-"].bank.items["4338"], { n = 40, b = 0, c = 7 })
        t.truthy(ns.Detect.version > before, "plans are rebuilt")
    end)

    t.it("loaded after login (no PLAYER_LOGIN): its login work runs at ADDON_LOADED", function()
        local _, chat = setup(100 * 10000, { lateLoad = true })
        local state = ForeverAHPlannerDB.chars["Tester-"]
        t.eq({ state.gold, state.faction }, { 100 * 10000, "Alliance" }, "gold and faction read")
        SlashCmdList.FOREVERAHPLANNER("status")
        t.truthy(#chat > 0)
    end)

    t.it("records where vendors are and what they sell; a plan goes to the one that has its reagent", function()
        local ns, chat = setup(100 * 10000)
        FAHP_Data.recipeSources = nil -- reagent vendors only (recipe sources: their own test)
        local function item(id, count)
            return { itemID = id, stackCount = count, isBound = false,
                hyperlink = "|cffffffff|Hitem:" .. id .. "::::::::60:::::::::|h[x]|h|r" }
        end
        world.mapNames = { [1453] = "Stormwind City", [1455] = "Ironforge", [1434] = "Stranglethorn Vale" }
        -- 30 s within a city, 8 min between Stormwind and Ironforge.
        world.seconds = function(fromMap, _, _, toMap)
            local from = fromMap == "player" and world.pos.map or fromMap
            return from == toMap and 30 or 480
        end
        -- Your AH in Stormwind; a Blackwater one in Booty Bay (named by its subzone).
        world.pos, world.npc = { map = 1453, x = 0.61, y = 0.71 }, "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        fire("AUCTION_HOUSE_CLOSED")
        world.pos, world.npc, world.subzone = { map = 1434, x = 0.27, y = 0.76 }, "goblin", "Booty Bay"
        fire("AUCTION_HOUSE_SHOW")
        fire("AUCTION_HOUSE_CLOSED")
        t.truthy(chatHas(chat, "Recorded the Blackwater AH in Booty Bay"))
        -- The only vendor seen selling vials stands in Ironforge.
        world.pos, world.npc, world.npcName, world.subzone = { map = 1455, x = 0.3, y = 0.6 }, "Alliance", "Gerrig", nil
        world.merchant = { { 3371, 20, 5 }, { 2320, 10, 1 } } -- vials 20c for 5, thread 10c
        fire("MERCHANT_SHOW")
        fire("MERCHANT_CLOSED")
        local m = ForeverAHPlannerDB.places.merchant[1]
        t.eq({ m.npc, m.name, m.items[3371], m.items[2320] }, { "Gerrig", "Ironforge", 4, 10 })
        -- Back in Stormwind with herbs and Minor Healing Potion known: the plan goes to Gerrig.
        world.merchant, world.npcName = nil, nil
        world.pos = { map = 1453, x = 0.6, y = 0.7 }
        world.containers[0] = { item(2447, 30), item(765, 20) }
        world.bags[2447], world.bags[765] = 30, 20
        fire("BAG_UPDATE_DELAYED")
        world.trade = { skillLine = 171, name = "Alchemy", rank = 280, max = 300, recipes = { [2330] = true } }
        fire("TRADE_SKILL_SHOW")
        local most = ns.BuildPlans(true).plans.most
        local detour, vials
        for i, st in ipairs(most.steps) do
            if st.type == "vendorbuy" and st.itemId == 3371 then
                vials = i
            elseif st.type == "travel" and st.detour then
                detour = i
            end
        end
        t.truthy(vials and detour == vials - 1, "a trip to Gerrig right before the vials")
        t.eq({ most.steps[detour].npc, most.steps[detour].place, most.steps[detour].minutes }, { "Gerrig", "Ironforge", 8 })
        t.eq({ most.steps[vials].npc, most.steps[vials].place }, { "Gerrig", "Ironforge" })
        SlashCmdList.FOREVERAHPLANNER("plans")
        t.truthy(rowWith(planRows(), "Go to Gerrig in Ironforge"), "the trip row")
        t.truthy(rowWith(planRows(), "Buy 60 x item 3371 from Gerrig"), "the vials row")
        -- Following: opening a vendor there finishes the trip.
        click("Follow")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        local guard = 0
        while not (ns.Run.Current(run, GetServerTime()).detour) and guard < 30 do
            click("Done")
            guard = guard + 1
        end
        local trip = ns.Run.Current(run, GetServerTime())
        t.eq({ trip.type, trip.where, trip.npc }, { "travel", "vendor", "Gerrig" })
        t.truthy(panelText():find("Done when you open the vendor's goods%."), panelText())
        t.truthy(not panelText():find("auctioneer"), "not the AH's wording")
        -- Another vendor (no vials) doesn't finish it, and says whose it is (11 Dec 2026: a
        -- different cooking vendor than the plan's finished the trip).
        world.npcName, world.merchant = "Someone Else", { { 2320, 10, 1 } }
        fire("MERCHANT_SHOW")
        t.eq(trip.status, "todo")
        t.truthy(chatHas(chat, "This vendor doesn't sell .*%. The plan's is Gerrig in Ironforge%."))
        fire("MERCHANT_CLOSED")
        -- Gerrig, whose goods load after the window opens: done once they have.
        world.npcName, world.merchant = "Gerrig", nil
        fire("MERCHANT_SHOW")
        t.eq(trip.status, "todo", "goods not loaded yet")
        world.merchant = { { 3371, 20, 5 }, { 2320, 10, 1 } }
        fire("MERCHANT_UPDATE")
        t.eq(trip.status, "done")
        t.eq(ns.Run.Current(run, GetServerTime()).type, "vendorbuy")
        -- A bank trip finishes on opening the bank, and the panel shows the next step at once
        -- (7 Dec 2026: it looked unfinished until a bag update redrew the panel).
        fire("MERCHANT_CLOSED")
        ns.StepPanel.Start({ kind = "most", title = "Most", steps = {
            { type = "travel", where = "bank", detour = true, place = "Stormwind City", minutes = 0.5, estimated = true },
            { type = "collect", where = "bank", place = "Stormwind City", qty = 5, items = { { itemId = 765, qty = 5 } } },
        } })
        t.truthy(panelText():find("Go to the bank in Stormwind City"), panelText())
        t.truthy(panelText():find("Done when you open the bank%."), panelText())
        fire("BANKFRAME_OPENED")
        t.eq(ForeverAHPlannerDB.chars["Tester-"].run.steps[1].status, "done")
        t.truthy(not panelText():find("Go to the bank in Stormwind City"), panelText())
        t.truthy(panelText():find("Get 5 items"), panelText())
    end)

    t.it("plans from what you hold and know: collect, buy reagents, vendor vials, craft, post", function()
        local ns, chat = setup(100 * 10000)
        local function item(id, count)
            return { itemID = id, stackCount = count, isBound = false,
                hyperlink = "|cffffffff|Hitem:" .. id .. "::::::::60:::::::::|h[x]|h|r" }
        end
        -- 30 Peacebloom in your bags, 20 Silverleaf in the bank; you know Minor Healing Potion
        -- and Transmute: Arcanite.
        world.containers[0] = { item(2447, 30) }
        world.bags[2447] = 30
        holdStone()
        world.containers[6] = { item(765, 20) }
        fire("BANKFRAME_OPENED")
        fire("BANKFRAME_CLOSED")
        world.trade = { skillLine = 171, name = "Alchemy", rank = 280, max = 300,
            recipes = { [2330] = true, [17187] = true } }
        world.recipeCooldowns[17187] = 0
        fire("TRADE_SKILL_SHOW")
        SlashCmdList.FOREVERAHPLANNER("plans")
        t.truthy(planRows()[1].text:find("^1 Get 20 items from your bank"), planRows()[1].text)
        -- Its tooltip: a short title, then one line per item (a long first line doesn't wrap).
        local row = planRows()[1].row
        row.scripts.OnEnter(row)
        t.eq(plain(GameTooltip.lines[1]), "Get 20 items from your bank")
        t.eq(plain(GameTooltip.lines[2]), "20 x item 765")
        t.truthy(rowWith(planRows(), "Craft 60 x item 118"), "the potion craft")
        t.truthy(rowWith(planRows(), "Craft 1 x item 12360 cast 1 of 2 47 h cd"), "the transmute's first cast")
        t.truthy(rowWith(planRows(), "Craft 1 x item 12360 cast 2 of 2 in 47 h"), "its second, 47 h later")
        t.truthy(rowWith(planRows(), "Buy 60 x item 3371 from a vendor 4c 2s 40c$"), "vials from a vendor, said on the row")
        click("Follow")
        local run = ForeverAHPlannerDB.chars["Tester-"].run
        t.truthy(chatHas(chat, "Step 1 of %d+: Get from your bank: 20 x item 765"))
        t.truthy(panelText():find("Get 20 items"), panelText())
        t.truthy(panelText():find("Open your bank and take:"))
        -- Taking the Silverleaf out of the bank finishes the step.
        world.bags[765] = 20
        fire("BAG_UPDATE_DELAYED")
        t.eq(run.steps[1].status, "done")
        t.truthy(chatHas(chat, "Step 1 done: collected 20%."))
        -- Casting the transmute while its step still waits for its bars to be bought (you had
        -- them already): the cast counts; the second waits 47 h, so plan order resumes.
        local transmute, second
        for _, s in ipairs(run.steps) do
            if s.type == "craft" and s.spellId == 17187 then
                if transmute then
                    second = second or s
                else
                    transmute = s
                end
            end
        end
        t.truthy(ns.Run.Blocker(run, transmute), "waiting for its bars")
        world.recipeCooldowns[17187] = 169200 -- the game starts its cooldown
        fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 17187)
        t.eq({ transmute.status, transmute.done }, { "done", 1 })
        t.eq(second.readyAt, GetServerTime() + 169200, "the second cast waits a cooldown from the real cast")
        t.eq(ns.Run.Current(run, GetServerTime()).type, "travel", "back to the trip to the AH")
        world.npc = "Alliance"
        fire("AUCTION_HOUSE_SHOW")
        -- Through the buys and posts with Done, up to the vendor's vials.
        local guard = 0
        while ns.Run.Current(run, GetServerTime()).type ~= "vendorbuy" and guard < 30 do
            click("Done")
            guard = guard + 1
        end
        local vials = ns.Run.Current(run, GetServerTime())
        t.truthy(panelText():find("Open a vendor that sells it"), panelText())
        fire("MERCHANT_SHOW")
        world.bags[3371] = 60
        fire("BAG_UPDATE_DELAYED")
        fire("MERCHANT_CLOSED")
        t.eq(vials.status, "done")
        -- The crafts: each cast of the recipe counts.
        local crafted = 0
        while ns.Run.Current(run, GetServerTime()) and ns.Run.Current(run, GetServerTime()).type == "craft" do
            local step = ns.Run.Current(run, GetServerTime())
            if step.itemId == 118 then
                t.truthy(panelText():find("%- Crafted 0 of 60"), panelText())
                t.truthy(panelText():find("Reagents for 60 casts, in your bags:"), panelText())
                t.truthy(panelText():find("60/60"), panelText())
                world.bags[2447], world.bags[765] = 60, 60
                for _ = 1, 59 do
                    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2330)
                end
                t.truthy(panelText():find("Crafted 59 of 60"), panelText())
                fire("UNIT_SPELLCAST_SUCCEEDED", "party1", "cast", 2330) -- someone else's cast
                t.eq(step.status, "todo")
                fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2330)
            end
            t.eq(step.status, "done")
            crafted = crafted + 1
        end
        t.eq(crafted, 1, "the potions; the transmute was done earlier")
        t.truthy(chatHas(chat, "done: crafted 60%."))
        t.eq(ns.Run.Current(run, GetServerTime()).type, "post")
        -- The transmute's cooldown started, so new plans cast it only once it's ready; and the 60
        -- potions in your bags are already being posted by the followed plan, so new plans don't
        -- sell them.
        world.containers[1] = { item(118, 60) }
        fire("BAG_UPDATE_DELAYED")
        t.eq(ns.CharState().bags.items["118"].n, 60)
        local result = ns.BuildPlans(true)
        for _, c in ipairs(result.plans.most.actions) do
            t.truthy(c.spellId ~= 17187 or c.readyIn == 169200, "waits for its cooldown")
            t.truthy(not (c.kind == "held" and c.key == "118"), "reserved by the followed plan")
        end
        -- Without a followed plan nothing is reserved: new plans sell the potions you hold.
        menu("Stop following")
        local again = ns.BuildPlans(true)
        local sells = false
        for _, c in ipairs(again.plans.most.actions) do
            sells = sells or (c.kind == "held" and c.key == "118")
        end
        t.truthy(sells, "without the plan, held potions are for sale")
    end)
    t.it("a recurring transmute: cast, wait with the panel saying when, a reminder, cast again", function()
        local ns, chat = setup(100 * 10000)
        local now = GetServerTime()
        GetServerTime = function() return now end
        queuedTimers()
        local function item(id, count)
            return { itemID = id, stackCount = count, isBound = false,
                hyperlink = "|cffffffff|Hitem:" .. id .. "::::::::60:::::::::|h[x]|h|r" }
        end
        -- Bars and crystals for two casts in your bags; you know Transmute: Arcanite, ready now.
        world.containers[0] = { item(12359, 2), item(12363, 2) }
        world.bags[12359], world.bags[12363] = 2, 2
        holdStone()
        world.trade = { skillLine = 171, name = "Alchemy", rank = 280, max = 300, recipes = { [17187] = true } }
        world.recipeCooldowns[17187] = 0
        fire("TRADE_SKILL_SHOW")
        flush(10) -- the recipes are read a moment after the window opens
        local plan = ns.BuildPlans(true).plans.most
        ns.StepPanel.Start(plan)
        local run = ns.CharState().run
        -- A step per cast (the user, 7 Dec 2026), each with its own post.
        local casts, posts = {}, {}
        for _, s in ipairs(run.steps) do
            if s.spellId == 17187 then
                casts[#casts + 1] = s
            elseif s.type == "post" and s.key == "12360" then
                posts[#posts + 1] = s
            end
        end
        t.eq(#casts, 2)
        t.eq({ casts[1].qty, casts[1].castNo, casts[2].castNo, casts[2].casts }, { 1, 1, 2, 2 })
        t.eq(ns.Run.Current(run, now), casts[1], "the cast starts its clock first")
        t.truthy(panelText():find("Cast 1 of 2: cast it now%. Each cast is its own step, one per 47 h cooldown"),
            panelText())
        t.eq(panelText():find("needs it in your bags"), nil, "the stone is in your bags")
        -- Put in the bank: the step says to take it out (it still counts as held).
        world.containers[3], world.bags[9149] = {}, nil
        fire("BAG_UPDATE_DELAYED")
        world.containers[6] = { { itemID = 9149, stackCount = 1, isBound = true,
            hyperlink = "|cffffffff|Hitem:9149::::::::60:::::::::|h[x]|h|r" } }
        fire("BANKFRAME_OPENED")
        fire("BANKFRAME_CLOSED")
        ns.StepPanel.Render()
        t.truthy(panelText():find("Take your item 9149 from your bank: Transmute: Arcanite needs it in your bags%."),
            panelText())
        t.eq(ns.Run.Current(run, now), casts[1], "still the step")
        fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 17187)
        t.eq(casts[1].status, "done")
        t.eq(casts[2].readyAt, now + 169200, "the second cast waits a cooldown from the first")
        t.truthy(ns.Run.Current(run, now) ~= casts[2], "on with the plan")
        flush(1)
        t.eq(timers[#timers][1], 169201, "a reminder when the cooldown ends")
        t.eq(ns.Run.Blocker(run, posts[1]), nil, "the first bar can be posted")
        t.truthy(ns.Run.Blocker(run, posts[2]), "the second bar's post waits for its cast")
        -- Do everything else; then the panel shows the second cast and when it's ready.
        local guard = 0
        while ns.Run.Current(run, now) and guard < 40 do
            flush(1) -- Done waits a moment after each step
            click("Done")
            guard = guard + 1
        end
        t.eq(posts[1].status, "done")
        t.truthy(chatHas(chat, "Nothing to do until Transmute: Arcanite is ready in"), chat[#chat])
        t.truthy(panelText():find("Craft 1 x"), panelText())
        t.truthy(panelText():find("Transmute: Arcanite is ready in 1d"), panelText())
        -- 47 h later the reminder fires and the second cast is the step.
        now = now + 169200
        flush()
        t.truthy(chatHas(chat, "Ready:.* Transmute: Arcanite is off cooldown%. Step " .. casts[2].index), chat[#chat])
        t.eq(ns.Run.Current(run, now), casts[2])
        fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 17187)
        t.eq(casts[2].status, "done")
        t.eq(ns.Run.Current(run, now), posts[2], "then the second bar's post")
        flush(1)
        click("Done")
        t.eq(posts[2].status, "done")
        -- The second cast, 47 h away, sits under a Later heading in the plan window.
        t.eq({ casts[1].later, casts[2].later }, { nil, true })
        SlashCmdList.FOREVERAHPLANNER("plans")
        local rows, at = planRows(), nil
        for i, r in ipairs(rows) do
            if r.text == string.upper(ns.PlanWindow.LATER) then
                at = i
            end
        end
        t.truthy(at, "a Later heading")
        t.truthy(rows[at + 1].text:find("^" .. casts[2].index .. " Craft"), rows[at + 1].text)
    end)
    t.it("recipe sources: /fahp source, and a vendor's recipe on the Investments tab with an untimed trip", function()
        local _, chat = setup(100 * 10000)
        world.professions = { indices = { 1 }, { "Alchemy", 280, 300, 171 } }
        fire("SKILL_LINES_CHANGED")
        world.trade = { skillLine = 171, name = "Alchemy", rank = 280, max = 300, recipes = { [2330] = true } }
        fire("TRADE_SKILL_SHOW")
        holdStone()
        SlashCmdList.FOREVERAHPLANNER("source arcanite")
        t.truthy(chatHas(chat, "Transmute: Arcanite:"), "the recipe")
        t.truthy(chatHas(chat, "Vendor: Alchemist Pestlezugg, Tanaris, "), "its vendor")
        SlashCmdList.FOREVERAHPLANNER("source nothing like it")
        t.truthy(chatHas(chat, "No recipe's name contains"))
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Investments")
        local trip = rowWith(planRows(), "Go to Alchemist Pestlezugg in Tanaris")
        t.truthy(trip, "an untimed trip to the vendor")
        t.truthy(plain(trip.text):find("travel time not known"), trip.text)
        local row = rowWith(planRows(), "Buy 1 x item 12958")
        t.truthy(row and plain(row.text):find("from Alchemist Pestlezugg"), "bought from the vendor")
        t.truthy(plain(row.row.extra.text):find("%d+ d back"), "with its payback")
        row.row.scripts.OnEnter(row.row)
        local tip = plain(table.concat(GameTooltip.lines, " "))
        t.truthy(tip:find("its list price: reputation may lower it"), tip)
        t.truthy(tip:find("Where it's learned:"), tip)
        -- Bought from a vendor, the recipe is in your bags, not the mailbox (11 Dec 2026).
        local learn = rowWith(planRows(), "Learn.*Transmute: Arcanite")
        learn.row.scripts.OnEnter(learn.row)
        tip = plain(table.concat(GameTooltip.lines, " "))
        t.truthy(tip:find("Right%-click the recipe in your bags%.") and not tip:find("mailbox"), tip)
        -- Shift-click links the recipe into the box you're typing in (the AH's search), even one
        -- the client hasn't loaded yet: asked for, then linked once it has (11 Dec 2026).
        local RECIPE = "|cffffffff|Hitem:12958::::::::60:::::::::|h[Recipe: Transmute Arcanite]|h|r"
        local asked, getInfo = 0, C_Item.GetItemInfo
        C_Item.GetItemInfo = function(id)
            if id == 12958 then
                asked = asked + 1
                return asked > 2 and "Recipe: Transmute Arcanite" or nil, asked > 2 and RECIPE or nil
            end
            return getInfo(id)
        end
        world.typing, world.inserted, world.shift = true, nil, true
        learn.row.scripts.OnClick(learn.row)
        t.eq(world.inserted, RECIPE)
        -- At the AH, not typing in chat: the addon puts its name in the AH's search box itself
        -- (the client's handler didn't, in game), on the Buy tab.
        local shown, mode = AuctionHouseFrame.IsShown, nil
        AuctionHouseFrame.IsShown = function() return true end
        AuctionHouseFrame.GetDisplayMode = function() return AuctionHouseFrameDisplayMode.CommoditiesSell end
        AuctionHouseFrame.SetDisplayMode = function(_, m) mode = m end
        world.typing, world.inserted, world.searchText = false, nil, nil
        learn.row.scripts.OnClick(learn.row)
        t.eq({ world.searchText, world.inserted, mode }, { "Recipe: Transmute Arcanite", nil, AuctionHouseFrameDisplayMode.Buy })
        -- Typing in chat at the AH: the link goes to chat.
        world.typing, world.searchText = true, nil
        learn.row.scripts.OnClick(learn.row)
        t.eq({ world.inserted, world.searchText }, { RECIPE, nil })
        world.shift = false
        AuctionHouseFrame.IsShown = shown
        C_Item.GetItemInfo = getInfo
    end)

    t.it("investments: the tab, buying a recipe, learning it, then crafting with it", function()
        local ns, chat = setup(100 * 10000)
        for n = 1, 60 do -- the tooltip's lines, in their usual font
            _G["GameTooltipTextLeft" .. n] = { size = 12,
                GetFont = function(self) return "Fonts\\FRIZQT__.TTF", self.size, "" end,
                SetFont = function(self, _, size) self.size = size end }
        end
        FAHP_Data.recipeSources = nil -- the AH's recipe (recipe sources: their own test)
        world.professions = { indices = { 1 }, { "Alchemy", 280, 300, 171 } }
        fire("SKILL_LINES_CHANGED")
        world.trade = { skillLine = 171, name = "Alchemy", rank = 280, max = 300, recipes = { [2330] = true } }
        fire("TRADE_SKILL_SHOW")
        holdStone()
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Investments")
        t.truthy(find("FontString", function(f) return f.text and plain(f.text) == "Investments" end))
        t.truthy(find("FontString", function(f) return f.text == "PAYS BACK" or (f.text and plain(f.text) == "PAYS BACK") end),
            "its own figures")
        local row = rowWith(planRows(), "Buy 1 x item 12958")
        t.truthy(row, "buy the recipe")
        t.truthy(plain(row.row.extra.text):find("%d+ d back"), "with its payback")
        row.row.scripts.OnEnter(row.row)
        -- The recipe's figures in their own two-column section; the price isn't said twice.
        -- Sections are apart by a small gap: a blank line in a tiny font, put back on hide.
        local gapAt
        for i, line in ipairs(GameTooltip.lines) do
            if line == "Recipe:" then
                gapAt = i - 1
            end
        end
        local gapLine = _G["GameTooltipTextLeft" .. gapAt]
        t.eq({ GameTooltip.lines[gapAt], gapLine.size }, { " ", 4 })
        GameTooltip.hooks.OnHide()
        t.eq(gapLine.size, 12, "its font back for the next tooltip")
        local tip = plain(table.concat(GameTooltip.lines, "\n"))
        t.truthy(tip:find("\n \nRecipe:\nTeaches | Transmute: Arcanite %(275%)\nNets after risk | .+ a day\n"
            .. "Pays for itself | in %d+ days"), tip)
        t.truthy(not tip:find("the most to pay"), tip)
        t.truthy(rowWith(planRows(), "Learn Transmute: Arcanite"))
        click("Follow")
        local run = ns.CharState().run
        t.eq(run.kind, "invest")
        local learn = run.steps[3]
        t.eq(learn.type, "learn")
        click("Done") -- the trip
        click("Done") -- the recipe, bought
        t.eq(ns.Run.Current(run, GetServerTime()), learn)
        t.truthy(panelText():find("Learn Transmute: Arcanite"), panelText())
        t.truthy(panelText():find("Pays back %d+ day"), panelText())
        t.truthy(panelText():find("right%-click it in your bags"), panelText())
        -- Learning it (the recipe came out of the mailbox) finishes the step and the plan.
        fire("NEW_RECIPE_LEARNED", 17187)
        t.eq(learn.status, "done")
        t.truthy(chatHas(chat, "Step 3 done: learned Transmute: Arcanite%."))
        t.truthy(ns.Holdings.Known(ns.CharState())[17187], "Detect added it to what you know")
        -- Now the other plans craft with it, and it isn't offered again.
        local result = ns.BuildPlans(true)
        t.eq(#result.plans.invest.actions, 0)
        local crafts = false
        for _, c in ipairs(result.plans.most.actions) do
            crafts = crafts or (c.spellId == 17187 and not c.learn)
        end
        t.truthy(crafts, "the transmute is a known craft now")
    end)

    t.it("records a profession trainer, then plans to train its recipes", function()
        local ns, chat = setup(100 * 10000)
        world.professions = { indices = { 1 }, { "Alchemy", 280, 300, 171 } }
        fire("SKILL_LINES_CHANGED")
        world.trade = { skillLine = 171, name = "Alchemy", rank = 280, max = 300, recipes = { [17187] = true } }
        fire("TRADE_SKILL_SHOW")
        C_Spell = { GetSpellName = function(id)
            return ({ [17187] = "Transmute: Arcanite", [2330] = "Minor Healing Potion" })[id]
        end }
        world.trainer = { tradeskill = true, filters = { available = true, unavailable = false, used = true }, step = 3,
            services = {
                { name = "Minor Healing Potion", type = "available", cost = 100, skill = "Alchemy", level = 1 },
                { name = "Transmute: Arcanite", type = "used", cost = 50000, skill = "Alchemy", level = 275 },
                { name = "Artisan Alchemy", type = "available", cost = 500000, skill = "Alchemy", level = 225 },
            } }
        fire("TRAINER_SHOW")
        t.truthy(chatHas(chat, "Recorded the Alchemy trainer: 2 recipes with their cost and skill, and the rank Artisan"
            .. " for 50g%. Tick 'Unavailable'"), chat[#chat])
        local saved = ForeverAHPlannerDB.trainers[171]
        t.eq(saved.recipes[2330], { cost = 100, level = 1 })
        t.eq(saved.ranks[4].cost, 500000, "the step service: Artisan")
        fire("TRAINER_SERVICE_INFO_NAME_UPDATE") -- names settling: said once per visit
        local said = 0
        for _, line in ipairs(chat) do
            said = said + (line:find("Recorded the Alchemy trainer") and 1 or 0)
        end
        t.eq(said, 1, "not said again")
        fire("TRAINER_CLOSED")
        SlashCmdList.FOREVERAHPLANNER("status")
        t.truthy(chatHas(chat, "Trainers recorded: Alchemy 2 recipes %(0m ago%)%."))
        -- The Investments tab trains the potion recipe; training it finishes the step.
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Investments")
        t.truthy(rowWith(planRows(), "Train Minor Healing Potion"), "a Train row")
        t.truthy(rowWith(planRows(), "Train Minor Healing Potion  at your Alchemy trainer"), "where, on the row")
        -- Its trainer's place wasn't recorded (no position here): an untimed trip to it first.
        t.truthy(rowWith(planRows(), "Go to your Alchemy trainer  not recorded yet"), "the trip row")
        click("Follow")
        local run = ns.CharState().run
        t.eq({ run.steps[1].type, run.steps[1].where }, { "travel", "trainer" })
        t.truthy(panelText():find("Done when you talk to the trainer%."), panelText())
        fire("TRAINER_SHOW")
        fire("TRAINER_CLOSED")
        t.eq(run.steps[1].status, "done")
        local train = run.steps[2]
        t.eq(train.type, "train")
        t.truthy(panelText():find("Train Minor Healing Potion"), panelText())
        t.truthy(panelText():find("Step 2  |  Your trainer"), panelText())
        t.truthy(panelText():find("Talk to your Alchemy trainer and train it%."), panelText())
        fire("NEW_RECIPE_LEARNED", 2330)
        t.eq(train.status, "done")
        t.truthy(chatHas(chat, "Step 2 done: trained Minor Healing Potion%."))
    end)

    t.it("levels a profession: /fahp level, the Level step following your skill, the skill-up log", function()
        local ns, chat = setup(100 * 10000)
        world.professions = { indices = { 1 }, { "Alchemy", 60, 150, 171 } }
        fire("SKILL_LINES_CHANGED")
        world.trade = { skillLine = 171, name = "Alchemy", rank = 60, max = 150, recipes = { [2330] = true } }
        fire("TRADE_SKILL_SHOW")
        world.level = 15
        SlashCmdList.FOREVERAHPLANNER("level alchemy 200")
        t.truthy(chatHas(chat, "Alchemy stops at 150 %(Expert needs level 20%); planning to 150%."), chat[#chat - 1])
        t.truthy(chatHas(chat, "No recipe you know or have seen can give Alchemy points at 95"), chat[#chat])
        world.level = 60
        SlashCmdList.FOREVERAHPLANNER("level alchemy 200")
        local stops = 0
        for _, line in ipairs(chat) do
            stops = stops + (plain(line):find("Alchemy stops at") and 1 or 0)
        end
        t.eq(stops, 1, "at level 60 Expert can be trained: planned past 150 (stuck at 95 all the same)")
        SlashCmdList.FOREVERAHPLANNER("level alchemy 90")
        t.truthy(chatHas(chat, "Alchemy 60 to 90: about %d+ casts, "), chat[#chat - 2])
        t.truthy(chatHas(chat, "60%-90: .*about %d+ casts"))
        -- It opens the Leveling tab on that path: Alchemy picked, to 90, with its figures.
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        t.eq(window.shown, true)
        t.truthy(rowWith(planRows(), "Alchemy 60 / 150: to 90: about %d+ casts"), "the profession's line")
        t.truthy(rowWith(planRows(), "Level Alchemy 60 to 90"), "the Level row")
        t.truthy(find("FontString", function(f) return f.text and plain(f.text) == "CASTS" end), "its figures")
        local input = find("EditBox", function() return true end)
        t.eq(input.text, "90")
        input:SetFocus()
        input:SetText("80")
        input.scripts.OnEnterPressed(input)
        t.eq(ForeverAHPlannerDB.settings.levelTarget, 80)
        t.truthy(rowWith(planRows(), "Alchemy 60 / 150: to 80"), "replanned to 80")
        -- At or below the skill you have (60) becomes the next point up; 0 (the maximum) stays.
        input:SetFocus()
        input:SetText("10")
        input.scripts.OnEnterPressed(input)
        t.eq(ForeverAHPlannerDB.settings.levelTarget, 61, "10 is below Alchemy's 60: 61")
        t.eq(input.text, "61")
        t.truthy(chatHas(chat, "levelto set to 61 skill %(Alchemy is at 60 already%)"), chat[#chat])
        ns.SetSetting("levelto", 60)
        t.eq(ForeverAHPlannerDB.settings.levelTarget, 61, "the skill you have: 61 too")
        ns.SetSetting("levelto", 0)
        t.eq(ForeverAHPlannerDB.settings.levelTarget, 0, "0 is the maximum")
        t.eq(ns.SetSetting("levelto", 80), true)
        -- Saved on another character for a profession this one lacks (the settings are
        -- account-wide): the tab shows Alchemy, the box its planned skill, and 1 is refused.
        ForeverAHPlannerDB.settings.levelSkillLine, ForeverAHPlannerDB.settings.levelTarget = 197, 1
        ns.PlanWindow.Refresh()
        t.truthy(rowWith(planRows(), "Alchemy 60 / 150: to 95"), "Alchemy planned as far as it goes")
        t.eq(input.text, "95", "the box shows the skill planned to, not the 1 saved for Tailoring")
        ns.SetSetting("levelto", 1)
        t.eq(ForeverAHPlannerDB.settings.levelTarget, 61, "1 is below Alchemy's 60: 61")
        t.eq(ns.SetSetting("levelto", 80), true)
        t.eq(ForeverAHPlannerDB.settings.levelSkillLine, 171, "the target is for the profession shown")
        ns.PlanWindow.Refresh()
        t.truthy(rowWith(planRows(), "Alchemy 60 / 150: to 80"), "and the plans use it")
        -- While the plans rebuild with a new target, the box keeps it (not the last plans' 80).
        local timer = C_Timer
        queuedTimers()
        ns.SLICE_MS = -1 -- every pause gives the frame back
        input:SetFocus()
        input:SetText("85")
        input.scripts.OnEnterPressed(input)
        t.eq(ns.PlansBuilding(), true, "still building")
        t.eq(input.text, "85", "the number entered, while they build")
        flush()
        ns.SLICE_MS, C_Timer = 8, timer
        t.eq(input.text, "85")
        t.truthy(rowWith(planRows(), "Alchemy 60 / 150: to 85"), "built to 85")
        ns.PlanWindow.Refresh(true)
        t.eq(input.text, "85", "a later replan shows the planned skill again")
        SlashCmdList.FOREVERAHPLANNER("level alchemy 90 follow")
        local run = ns.CharState().run
        t.eq(run.kind, "level")
        local level = run.steps[#run.steps]
        t.eq({ level.type, level.from, level.to }, { "level", 60, 90 })
        local guard = 0
        while ns.Run.Current(run, GetServerTime()) ~= level and guard < 10 do
            click("Done")
            guard = guard + 1
        end
        t.truthy(panelText():find("Level Alchemy to 90"), panelText())
        t.truthy(panelText():find("88%% chance of a point at skill 60"), panelText())
        t.truthy(panelText():find("Skill 60 of 90"), panelText())
        -- Crafting: each craft is logged against the formula when the next one is made.
        fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2330)
        world.professions[1][2] = 61
        fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2330)
        t.eq(ForeverAHPlannerDB.skillups[8], { casts = 1, ups = 1, predicted = 0.875 })
        SlashCmdList.FOREVERAHPLANNER("skillups")
        t.truthy(chatHas(chat, "Predicted 80%-89%%: 1 crafts, 1 skill%-ups %(100%%; formula 88%%%)"), chat[#chat])
        -- At the profession's maximum no craft can raise it: not logged (the 25% bucket filled with
        -- bandages crafted at First Aid 225/225, 6 Dec 2026).
        world.professions[1][2], world.professions[1][3] = 150, 150
        fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2330)
        fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 2330)
        local logged = 0
        for _, e in pairs(ForeverAHPlannerDB.skillups) do
            logged = logged + e.casts
        end
        t.eq(logged, 1, "crafts at the maximum aren't logged")
        SlashCmdList.FOREVERAHPLANNER("skillups reset")
        t.eq(ForeverAHPlannerDB.skillups, {})
        world.professions[1][2], world.professions[1][3] = 61, 150
        -- The skill list moves the step; at 90 it's done.
        world.professions[1][2] = 75
        fire("SKILL_LINES_CHANGED")
        fire("SKILL_LINES_CHANGED") -- Detect and the panel both listen; the second sees Detect's reading
        t.eq(level.done, 15)
        world.professions[1][2] = 90
        fire("SKILL_LINES_CHANGED")
        fire("SKILL_LINES_CHANGED")
        t.eq(level.status, "done")
        t.truthy(chatHas(chat, "Step %d+ done: Alchemy is at 90%."))
        -- Plans opens the window on the Leveling tab, the plan you follow.
        menu("Plans")
        t.truthy(rowWith(planRows(), "Level Alchemy 60 to 90"), "the followed leveling plan's rows")
    end)

    t.it("levels past the maximum: a Rank step, done when the maximum rises", function()
        local ns, chat = setup(100 * 10000)
        world.professions = { indices = { 1 }, { "Alchemy", 70, 75, 171 } }
        fire("SKILL_LINES_CHANGED")
        world.trade = { skillLine = 171, name = "Alchemy", rank = 70, max = 75, recipes = { [2330] = true } }
        fire("TRADE_SKILL_SHOW")
        SlashCmdList.FOREVERAHPLANNER("level alchemy 90")
        t.truthy(chatHas(chat, "at 75: Journeyman Alchemy at your trainer, cost not seen yet"), chat[#chat])
        t.truthy(rowWith(planRows(), "Alchemy 70 / 75: to 90: about %d+ casts, %a+ .*; Journeyman at 75 %(trainer%)"),
            "the profession's line names the rank")
        t.truthy(rowWith(planRows(), "Train Journeyman Alchemy to 150"), "the Rank row")
        SlashCmdList.FOREVERAHPLANNER("level alchemy 90 follow")
        local run = ns.CharState().run
        local rank
        for _, s in ipairs(run.steps) do
            rank = rank or (s.type == "rank" and s)
        end
        t.truthy(rank, "a Rank step")
        local guard = 0
        while ns.Run.Current(run, GetServerTime()) ~= rank and guard < 10 do
            click("Done")
            guard = guard + 1
        end
        t.truthy(panelText():find("Train Journeyman Alchemy"), panelText())
        t.truthy(panelText():find("Talk to your Alchemy trainer and train Journeyman Alchemy%."), panelText())
        t.truthy(panelText():find("Maximum 75 to 150"), panelText())
        world.professions[1][2], world.professions[1][3] = 75, 150
        fire("SKILL_LINES_CHANGED")
        fire("SKILL_LINES_CHANGED")
        t.eq(rank.status, "done")
        t.truthy(chatHas(chat, "Step %d+ done: Journeyman Alchemy can now reach 150%."))
    end)

    t.it("Leveling tab: clicking another profession plans that one", function()
        local ns = setup(100 * 10000)
        -- A made-up Cooking recipe (Peacebloom -> potion), so two professions can level.
        FAHP_Data.recipes["900020"] = { 118, 1, { ["2447"] = 1 }, 185, 1, 60, 0, 0 }
        world.professions = { indices = { 1, 2, 3 }, { "Engineering", 90, 90, 202 }, { "Alchemy", 60, 90, 171 },
            { "Cooking", 20, 75, 185 } }
        fire("SKILL_LINES_CHANGED")
        world.trade = { skillLine = 202, name = "Engineering", rank = 90, max = 90, recipes = { [3931] = true } }
        fire("TRADE_SKILL_SHOW")
        world.trade = { skillLine = 171, name = "Alchemy", rank = 60, max = 90, recipes = { [2330] = true } }
        fire("TRADE_SKILL_SHOW")
        world.trade = { skillLine = 185, name = "Cooking", rank = 20, max = 75, recipes = { [900020] = true } }
        fire("TRADE_SKILL_SHOW")
        SlashCmdList.FOREVERAHPLANNER("plans")
        click("Leveling")
        t.truthy(rowWith(planRows(), "Level Alchemy 60 to 90"), "the first profession by default")
        -- Those that can level first; Engineering, at its maximum, under its own heading after them.
        local order = {}
        for _, r in ipairs(planRows()) do
            local name = r.text:match("(%a+) %d+ / %d+") or (r.text:find("CAN'T LEVEL NOW") and "heading")
            if name then
                order[#order + 1] = name
            end
        end
        t.eq(order, { "Alchemy", "Cooking", "heading", "Engineering" })
        -- The professions stay put; only the steps scroll (the user, 6 Dec 2026). No heading over the
        -- steps (18 Dec 2026).
        local window = find("Frame", function(f) return f.name == "ForeverAHPlannerPlans" end)
        local function scrolls(r)
            return r.row.parent.parent ~= window and r.row.parent.parent.kind == "ScrollFrame"
        end
        t.truthy(not scrolls(rowWith(planRows(), "Alchemy 60 / 90")), "a profession is fixed")
        t.eq(rowWith(planRows(), "THE WAY THERE"), nil, "no heading over the steps")
        t.truthy(scrolls(rowWith(planRows(), "Level Alchemy 60 to 90")), "a step scrolls")
        click("Quickest")
        for _, r in ipairs(planRows()) do
            t.truthy(scrolls(r), "other tabs: every row scrolls, nothing fixed left over: " .. r.text)
        end
        click("Leveling")
        t.truthy(find("FontString", function(f) return f.text and plain(f.text) == "60 to 90" end),
            "SKILL in a column wide enough for it")
        local cooking = rowWith(planRows(), "Cooking 20 / 75")
        t.truthy(cooking, "Cooking's line")
        cooking.row.scripts.OnClick(cooking.row)
        t.eq(ForeverAHPlannerDB.settings.levelSkillLine, 185)
        t.truthy(rowWith(planRows(), "Level Cooking 20 to 60"), "Cooking's steps now")
        t.truthy(not rowWith(planRows(), "Level Alchemy"), "Alchemy's are gone")
        -- Following Alchemy's path, the tab shows the followed steps; picking Cooking still shows Cooking's.
        local alchemy = rowWith(planRows(), "Alchemy 60 / 90")
        alchemy.row.scripts.OnClick(alchemy.row)
        click("Follow")
        cooking = rowWith(planRows(), "Cooking 20 / 75")
        cooking.row.scripts.OnClick(cooking.row)
        t.truthy(rowWith(planRows(), "Level Cooking 20 to 60"), "Cooking's steps, though you follow Alchemy's")
        t.truthy(rowWith(planRows(), "Cooking 20 / 75: to 60: .*no recipe you know or have seen gives a point past 60"),
            "planned as far as it goes, saying where it stops")
        -- Follow here switches to Cooking's plan (not Stop: Alchemy's is the one followed).
        click("Follow")
        local followed
        for _, st in ipairs(ns.CharState().run.steps) do
            followed = followed or st.skillLine
        end
        t.eq(followed, 185)
    end)
end
