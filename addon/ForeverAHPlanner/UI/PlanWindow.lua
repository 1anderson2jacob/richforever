-- The plan list window (/fahp plans): one tab per plan, its summary, then its steps in order.
-- Frame construction lives here; data and game-state calls go through Compat. The planner
-- itself (Planner/*.lua) stays pure.

local _, ns = ...
local Compat, DataFile = ns.Compat, ns.DataFile

local PlanWindow = {}
ns.PlanWindow = PlanWindow

local WIDTH, HEIGHT = 600, 500
local TAB_LABELS = { quickest = "Quickest", most = "Most by deadline", lowrisk = "Low risk", perhour = "Gold / hour" }

local money = DataFile.FormatMoneyShort
local frame, selected, result

local function gold(text)
    return "|cffffd100" .. text .. "|r"
end

local function gray(text)
    return "|cff9d9d9d" .. text .. "|r"
end

local function itemName(itemId)
    local name = Compat.ItemName(itemId)
    if not name then
        Compat.RequestItem(itemId)
        return "item " .. itemId
    end
    return name
end

local function placeName(where)
    if where == "neutral" then
        return "Blackwater AH"
    end
    local faction = result and result.own and result.own.faction or ""
    return (faction:gsub("^%l", string.upper)) .. " AH"
end

local function hoursText(days)
    local h = days * 24
    if h < 1 then
        return "under an hour"
    elseif h < 48 then
        return string.format("~%d h", math.floor(h + 0.5))
    end
    return string.format("~%.1f days", days)
end

--- One line per step, numbered. `travelMinutes` is the planned Blackwater round trip.
function PlanWindow.StepLines(plan, travelMinutes)
    local lines = {}
    for i, s in ipairs(plan.steps) do
        local text
        if s.type == "buy" then
            text = string.format("Buy up to %d x %s at %s or less  %s", s.qty, itemName(s.itemId), money(s.price),
                gray("(" .. placeName(s.where) .. ", about " .. money(s.action.avgBuy) .. " each)"))
        elseif s.type == "post" then
            text = string.format("Post %d x %s at %s  %s", s.qty, itemName(s.itemId), money(s.price),
                gray("(" .. placeName(s.where) .. ", not below " .. money(s.minPrice) .. ")"))
        elseif s.type == "vendor" then
            text = string.format("Sell %d x %s to a vendor for %s each", s.qty, itemName(s.itemId), money(s.price))
        elseif s.type == "travel" and s.where == "neutral" then
            text = "|cff66bbffGo to a Blackwater AH|r " .. gray(string.format(
                "(Booty Bay, Gadgetzan or Everlook; round trip planned at %d min, /fahp set travel)", travelMinutes))
        elseif s.type == "travel" then
            text = "|cff66bbffGo back to the " .. placeName(s.where) .. "|r"
        end
        lines[#lines + 1] = string.format("%d. %s", i, text or s.type)
    end
    return lines
end

local function summaryText(plan, env)
    local lines = {}
    lines[#lines + 1] = gold(plan.title)
    if plan.kind == "quickest" then
        lines[1] = lines[1] .. gray("  goal: make " .. money(env.goldTarget) .. " profit (/fahp set target)")
    elseif plan.kind == "most" then
        lines[1] = lines[1] .. gray(string.format("  window %d days", env.windowDays))
    elseif plan.kind == "lowrisk" then
        lines[1] = lines[1] .. gray("  capital cap " .. money(plan.capitalCap))
    elseif plan.kind == "perhour" then
        lines[1] = lines[1] .. gray(string.format("  session %d min", env.sessionMinutes))
    end
    if #plan.actions > 0 then
        lines[#lines + 1] = string.format("Expected profit %s  |  risk %s (%s)  |  capital %s",
            gold(money(plan.profit)), money(plan.risk), plan.riskLevel, money(plan.capital))
        lines[#lines + 1] = string.format("Your time ~%d min  |  sells in %s  |  %d actions",
            math.ceil(plan.minutes), hoursText(plan.days), #plan.actions)
        for _, s in ipairs(plan.strengths) do
            lines[#lines + 1] = "|cff20ff20+|r " .. s
        end
    end
    lines[#lines + 1] = "|cffff8020!|r " .. plan.mainRisk
    return table.concat(lines, "\n")
end

local function render()
    if not frame or not frame:IsShown() then
        return
    end
    for kind, tab in pairs(frame.tabs) do
        if kind == selected then
            tab:Disable()
        else
            tab:Enable()
        end
    end
    if not result.plans then
        frame.summary:SetText("|cffff5555" .. result.error .. "|r")
        frame.steps:SetText("")
        frame.footer:SetText("")
        return
    end
    local plan = result.plans[selected]
    frame.summary:SetText(summaryText(plan, result.env))
    local steps = PlanWindow.StepLines(plan, result.env.travelMinutes)
    frame.steps:SetText(#steps > 0 and table.concat(steps, "\n") or gray("No steps."))
    frame.content:SetHeight(math.max(1, frame.steps:GetStringHeight() + 8))
    frame.footer:SetText(gray(result.footer .. "  |  Inputs: /fahp set"))
end

--- Re-render soon after item names arrive from the server (several come at once).
local pending = false
local function renderSoon()
    if pending then
        return
    end
    pending = true
    Compat.After(0.3, function()
        pending = false
        render()
    end)
end

local function create()
    local f = CreateFrame("Frame", "ForeverAHPlannerPlans", UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(WIDTH, HEIGHT)
    f:SetPoint("CENTER")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetFrameStrata("DIALOG")
    table.insert(UISpecialFrames, "ForeverAHPlannerPlans") -- Escape closes it

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", f, "TOP", 0, -5)
    title:SetText("Forever AH Planner: plans")

    f.tabs = {}
    local x = 12
    for _, kind in ipairs(ns.Plans.ORDER) do
        local tab = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        tab:SetSize(138, 22)
        tab:SetPoint("TOPLEFT", f, "TOPLEFT", x, -30)
        tab:SetText(TAB_LABELS[kind])
        tab:SetScript("OnClick", function()
            selected = kind
            render()
        end)
        f.tabs[kind] = tab
        x = x + 144
    end

    local summary = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    summary:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -62)
    summary:SetWidth(WIDTH - 32)
    summary:SetJustifyH("LEFT")
    summary:SetJustifyV("TOP")
    summary:SetSpacing(2)
    f.summary = summary

    local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -170)
    scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -32, 40)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(WIDTH - 52, 1)
    scroll:SetScrollChild(content)
    f.content = content

    local steps = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    steps:SetPoint("TOPLEFT", content, "TOPLEFT", 2, -2)
    steps:SetWidth(WIDTH - 56)
    steps:SetJustifyH("LEFT")
    steps:SetJustifyV("TOP")
    steps:SetSpacing(3)
    f.steps = steps

    local refresh = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    refresh:SetSize(90, 22)
    refresh:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
    refresh:SetText("Replan")
    refresh:SetScript("OnClick", function()
        PlanWindow.Refresh()
    end)

    local footer = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    footer:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 16, 16)
    footer:SetPoint("RIGHT", refresh, "LEFT", -8, 0)
    footer:SetJustifyH("LEFT")
    f.footer = footer

    f:SetScript("OnShow", function(self)
        self:RegisterEvent("GET_ITEM_INFO_RECEIVED")
    end)
    f:SetScript("OnHide", function(self)
        self:UnregisterEvent("GET_ITEM_INFO_RECEIVED")
    end)
    f:SetScript("OnEvent", renderSoon)
    f:Hide()
    return f
end

--- Rebuild the plans from the current gold and data, then redraw.
function PlanWindow.Refresh()
    result = ns.BuildPlans()
    render()
end

--- Open (or close, if open) the window. Returns false and the error when the frame can't be
--- built, e.g. a template missing on this client; the caller then prints plans to chat.
function PlanWindow.Toggle()
    if not frame then
        local ok, made = pcall(create)
        if not ok then
            return false, made
        end
        frame = made
    end
    if frame:IsShown() then
        frame:Hide()
        return true
    end
    selected = selected or "most"
    frame:Show()
    PlanWindow.Refresh()
    return true
end

return PlanWindow
