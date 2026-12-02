-- Smoke test for the WoW-facing files (Compat, Core, UI): loads the whole addon in .toc order
-- against stubbed WoW globals, fires the login events and runs the slash commands. It catches
-- runtime errors (nil fields, typos) offline; layout and real API behavior still need the game.
-- luacheck: globals CreateFrame UIParent UISpecialFrames DEFAULT_CHAT_FRAME UnitFactionGroup UnitName
-- luacheck: globals GetRealmName GetServerTime GetMoney C_GameRules C_Item C_Timer Enum SlashCmdList
-- luacheck: globals ForeverAHPlannerDB SLASH_FOREVERAHPLANNER1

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
            Disable = function(self) self.enabled = false end,
            CreateFontString = function() return stub("FontString") end,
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

    local function setup(money)
        frames = {}
        local chat = {}
        CreateFrame = function(kind) return stub(kind) end
        UIParent, UISpecialFrames = stub("UIParent"), {}
        DEFAULT_CHAT_FRAME = { AddMessage = function(_, msg) chat[#chat + 1] = msg end }
        UnitFactionGroup = function() return "Alliance" end
        UnitName = function() return "Tester" end
        GetRealmName = function() return "" end
        GetServerTime = function() return FAHP_Data.generatedAt + 600 end
        GetMoney = function() return money end
        Enum = { GameRule = { HardcoreRuleset = 10, RPRuleset = 214, PvPRuleset = 213 } }
        C_GameRules = { IsGameRuleActive = function() return false end } -- Normal ruleset
        C_Item = {
            GetItemNameByID = function(id) return id == 4338 and "Mageweave Cloth" or nil end,
            RequestLoadItemDataByID = function() end,
        }
        C_Timer = { After = function(_, fn) fn() end }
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
        events.scripts.OnEvent(events, "PLAYER_LOGIN")
        return ns, chat
    end

    local function find(kind, predicate)
        for _, f in ipairs(frames) do
            if f.kind == kind and predicate(f) then
                return f
            end
        end
    end

    t.it("loads every .toc file and opens the plan window", function()
        local _, chat = setup(100 * 10000)
        t.eq(#chat, 0) -- data is fresh, nothing to warn about at login
        SlashCmdList.FOREVERAHPLANNER("plans")
        local summary = find("FontString", function(f) return f.text and f.text:find("Most gold by deadline") end)
        t.truthy(summary, "summary shows the default tab")
        local steps = find("FontString", function(f) return f.text and f.text:find("^1%. Buy") end)
        t.truthy(steps and steps.text:find("Mageweave Cloth"), "steps name items")
        t.truthy(steps.text:find("item 15226"), "unknown names fall back to the id")
        t.truthy(steps.text:find("Go to a Blackwater AH"), "travel step")
        t.truthy(steps.text:find("round trip planned at 8 min"), "travel time shown")
        t.eq(#chat, 0)
    end)

    t.it("says the quickest target is profit", function()
        setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        local tab = find("Button", function(f) return f.text == "Quickest" end)
        tab.scripts.OnClick(tab)
        t.truthy(find("FontString", function(f) return f.text and f.text:find("goal: make 100g profit") end))
    end)

    t.it("switches tabs, replans and closes", function()
        setup(100 * 10000)
        SlashCmdList.FOREVERAHPLANNER("plans")
        local tab = find("Button", function(f) return f.text == "Gold / hour" end)
        tab.scripts.OnClick(tab)
        t.truthy(find("FontString", function(f) return f.text and f.text:find("Best gold per hour") end))
        t.eq(tab.enabled, false)
        local replan = find("Button", function(f) return f.text == "Replan" end)
        replan.scripts.OnClick(replan)
        SlashCmdList.FOREVERAHPLANNER("plans")
        local window = find("Frame", function(f) return f.scripts.OnDragStart end)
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
        SlashCmdList.FOREVERAHPLANNER("set")
        t.truthy(chat[#chat]:find("/fahp set travel"))
    end)

    t.it("fills in settings added after the saved copy was made", function()
        setup(0)
        ForeverAHPlannerDB.settings.windowDays = nil
        local events = eventFrame()
        events.scripts.OnEvent(events, "ADDON_LOADED", "ForeverAHPlanner")
        t.eq(ForeverAHPlannerDB.settings.windowDays, 3)
    end)
end
