-- The minimap button: the addon's coin icon on the minimap's edge. Click opens the plan window
-- (on the plan you follow); drag moves it around the edge. /fahp minimap hides or shows it.
-- Where it sits and whether it's hidden are saved account-wide (ForeverAHPlannerDB.ui).

local _, ns = ...
local Compat = ns.Compat

local MinimapButton = {}
ns.MinimapButton = MinimapButton

local RADIUS_EXTRA = 10 -- past the minimap's edge, like other addons' buttons
local DEFAULT_ANGLE = 200 -- degrees, counter-clockwise from the right: lower left
local button

local function ui()
    ForeverAHPlannerDB.ui = ForeverAHPlannerDB.ui or {}
    return ForeverAHPlannerDB.ui
end

--- Put the button on the minimap's edge at `angle` degrees.
local function place(angle)
    local radius = (Minimap:GetWidth() or 140) / 2 + RADIUS_EXTRA
    local a = math.rad(angle)
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * radius, math.sin(a) * radius)
end

--- While dragging: follow the cursor around the edge.
local function followCursor()
    local cx, cy = Minimap:GetCenter()
    if not cx then
        return
    end
    local x, y = Compat.CursorPosition()
    local angle = math.deg(math.atan2(y - cy, x - cx))
    ui().minimapAngle = angle
    place(angle)
end

local function create()
    local b = CreateFrame("Button", "ForeverAHPlannerMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local background = b:CreateTexture(nil, "BACKGROUND")
    background:SetSize(20, 20)
    background:SetPoint("TOPLEFT", b, "TOPLEFT", 7, -5)
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("TOPLEFT", b, "TOPLEFT", 7, -6)
    icon:SetTexture("Interface\\Icons\\INV_Misc_Coin_02")
    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    b:SetScript("OnClick", function()
        local following = ns.StepPanel.Following()
        local ok, err = ns.PlanWindow.Toggle(following and following.kind)
        if not ok then
            Compat.Print("The plan window failed to open (" .. tostring(err) .. "). /fahp plans chat prints them.")
        end
    end)
    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", followCursor)
    end)
    b:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    b:SetScript("OnEnter", function(self)
        Compat.ShowTooltip(self, nil, { "Forever AH Planner", "Click: plans. Drag: move. /fahp minimap hides it." })
    end)
    b:SetScript("OnLeave", Compat.HideTooltip)
    return b
end

--- Show the button unless you hid it. Called at login.
function MinimapButton.OnLogin()
    if not Minimap then
        return
    end
    if not button then
        local ok, made = pcall(create)
        if not ok then
            Compat.Print("The minimap button failed to load (" .. tostring(made) .. "). /fahp plans opens the plans.")
            return
        end
        button = made
    end
    place(ui().minimapAngle or DEFAULT_ANGLE)
    if ui().minimapHidden then
        button:Hide()
    else
        button:Show()
    end
end

--- /fahp minimap: hide or show the button.
function MinimapButton.Toggle()
    ui().minimapHidden = not ui().minimapHidden
    MinimapButton.OnLogin()
    Compat.Print(ui().minimapHidden and "Minimap button hidden (/fahp minimap shows it again)."
        or "Minimap button shown.")
end

return MinimapButton
