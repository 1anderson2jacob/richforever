-- The plan window (/fahp plans): one tab per plan; its figures (profit, risk, capital, time,
-- selling time), strengths and main risk; then its steps as rows grouped by where you'll be.
-- Hovering a row shows the item's tooltip and the step's details; clicking it opens the step
-- panel on that step. On the tab you follow, rows are the followed steps, marked done /
-- skipped / current. A last tab, Settings, holds the settings that shape every plan. Frame
-- construction lives here; game-state calls go through Compat. The planner itself
-- (Planner/*.lua) stays pure.

local _, ns = ...
local Compat, DataFile = ns.Compat, ns.DataFile
local Style = ns.Style

local PlanWindow = {}
ns.PlanWindow = PlanWindow

local WIDTH, HEIGHT = 620, 564
local ROW_HEIGHT = 18
local ROWS_TOP = 170 -- where the rows start, below the figures and the main-risk bar
-- The steps' column labels over the scrolling list, and the rule under them (15 Dec 2026).
local COLUMNS_HEIGHT = 18
-- The figures sit on a darker panel, five equal columns split by thin rules (15 Dec 2026).
local STATS_TOP, STATS_HEIGHT, STATS_LEFT = 82, 54, 10 -- label, value, caption
local BANNER_GAP, BANNER_HEIGHT = 6, 20 -- the main-risk bar under the figures
local STATS_COLUMN = math.floor((WIDTH - 2 * STATS_LEFT) / 5)
local FOOTER_TOP = 62 -- the scrolling lists end this far above the window's bottom, over the footer's rule
-- A row's cells: justify, left edge, width. The column labels use the same.
local CELLS = {
    mark = { "CENTER", 0, 18 },
    num = { "RIGHT", 18, 22 },
    action = { "LEFT", 46, 34 },
    item = { "LEFT", 84, 206 },
    risk = { "LEFT", 294, 46 }, -- the item's risk level
    -- Price each and what the step comes to (the user, 18 Dec 2026: "50 x Medium Leather 55s in all"
    -- after the name crowded it, and a buy's max price beside its planned total read as a mismatch).
    -- Their coins line up by kind (moneyCell).
    each = { "RIGHT", 344, 74 },
    total = { "RIGHT", 422, 86 },
    extra = { "LEFT", 512, 48 },
    heading = { "LEFT", 18, 530 },
}
local COLUMN_LABELS = { num = "#", action = "STEP", risk = "RISK", each = "EACH", total = "TOTAL" }
local ROW_CELLS = { "mark", "num", "action", "item", "risk", "each", "total", "extra", "heading" }
local TAB_LABELS = { quickest = "Quickest", most = "Deadline", invest = "Investments", level = "Leveling",
    settings = "Settings" }
local SETTINGS_TAB = "settings"
-- The Settings tab is the gear button of the game's damage meter (the user, 7 Dec 2026; atlases from
-- Blizzard_DamageMeter's DamageMeterSettingsDropdownButton.xml), not a label. While selected it
-- shows the "open" look.
local SETTINGS_ATLAS = "common-dropdown-a-button-settings-%sshadowless"
-- Placed by eye from a screenshot (7 Dec 2026): the atlas draws the gear in the top of its
-- square with ~7 px spare below and ~4 px each side, so at 27 px (its own size) the gear is as
-- tall as a tab's visible face when its top sits 1 px above the tab row's (-31 against -30),
-- and its right edge meets the Replan button's when the square ends 11 px from the window's.
local SETTINGS_TAB_SIZE, SETTINGS_TAB_RIGHT, SETTINGS_TAB_TOP = 27, -11, -31
local SETTINGS_TAB_GAP = 2 -- with the atlas's and the tab art's own margins, the tabs' visible gap
local RISK_COLORS = Style.RISK_COLORS
-- Small icons for the followed plan's rows (fonts have no check mark or arrow).
local ICON_DONE = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14|t"
local ICON_CURRENT = "|TInterface\\Buttons\\UI-SpellbookIcon-NextPage-Up:16|t"

-- Each plan's own input, edited in the window (the same settings as /fahp set).
local INPUTS = {
    quickest = { setting = "target", label = "Profit goal", unit = "g" },
    most = { setting = "window", label = "Window", unit = "days" },
    invest = { setting = "payback", label = "Pays back in", unit = "days" },
    level = { setting = "levelto", label = "Level to", unit = "skill" },
}

-- The Settings tab (7 Dec 2026, the user's list and the handoff's): number boxes (ns.SetSetting)
-- and check boxes (ns.SetToggle), under headings. `needs` dims a row while that toggle is off.
local SETTING_ROWS = {
    { heading = "Plans" },
    { number = "session", label = "Play session", unit = "min",
        note = "Deadline plans this much play today; short cooldowns are cast within it." },
    { number = "capital", label = "Most gold to tie up", unit = "g",
        note = "Quickest and Deadline spend at most this. 0 = all your gold." },
    { number = "minprofit", label = "Minimum profit per step", unit = "s",
        note = "After risk. Steps that make less are left out." },
    { heading = "Travel" },
    -- Where travel times come from (location-aware planning): Shortest Path Forever, or a link
    -- to get it (the user, 7 Dec 2026: point people to install it; chat can't open links).
    { status = "travel", label = "Travel times" },
    { toggle = "blackwater", label = "Travel to a Blackwater AH",
        note = "Off: buy and sell on your faction's AH only." },
    { number = "travel", label = "Blackwater round trip", unit = "min", needs = "blackwater",
        note = "There and back, for a trip Shortest Path Forever can't time." },
    { heading = "Crafting and what you hold" },
    { toggle = "stations", label = "Craft at workstations",
        note = "Recipes needing a workstation other than an anvil, forge or cooking fire (Tanning Rack, Fermenter, ...)." },
    { toggle = "bank", label = "Use items in your bank", note = "Sell and craft with what's in your bank." },
    { toggle = "bags", label = "Use items in your bags", note = "Sell and craft with what's in your bags and mailbox." },
    -- Display (12 Dec 2026, the user's request): kept in ForeverAHPlannerDB.ui, not plan inputs,
    -- so they don't rebuild the plans.
    { heading = "Display" },
    { quiet = "quiet", label = "Hide chat messages", dimmedBy = "silent",
        note = "Replies to /fahp commands, errors and cooldown reminders still show." },
    { quiet = "silent", label = "Hide all chat messages",
        note = "Nothing in chat at all: not replies to /fahp commands, errors or reminders." },
    { opacity = "planopacity", label = "Plan window opacity" },
    { heading = "Step panel" },
    { stepOption = "snapah", label = "Snap to the auction house", note = "It sits beside the auction window while that's open." },
    { stepOption = "snapbank", label = "Snap to the bank", note = "It sits beside the bank window while that's open." },
    { stepOption = "hidecombat", label = "Hide in combat", note = "It comes back when the fight ends." },
    { stepOption = "hideinstance", label = "Hide in instances", note = "Dungeons, raids and battlegrounds." },
    { opacity = "stepopacity", label = "Background" },
    { nextSteps = true, label = "Next steps shown",
        note = "How many steps the step panel lists under the current one." },
}
-- The rows scroll (since the Display rows, 12 Dec 2026: four sections don't fit above the footer).
local SETTING_ROW_HEIGHT, SETTING_HEADING_HEIGHT = 30, 24
local SETTINGS_WIDTH = WIDTH - 52 -- the scroll frame's, left of its scroll bar
local OPACITY_SLIDER_WIDTH = 160
local STEPS_SLIDER_WIDTH = 60 -- beside its note, like the check boxes

local NAME_RETRIES = 5 -- redraws, a second apart, while some rows still say "item N"

local plainMoney = DataFile.FormatMoney
local coins = Style.MoneyShort
local frame, selected, result
-- The step clicked to highlight it and the steps tied to it: { steps = the list it's in, index }.
-- Another list (a replan, another tab, following or not) drops it.
local highlight
local HIGHLIGHT_COLOR = { 1, 0.82, 0 }
local HIGHLIGHT_ALPHA, RELATED_ALPHA = 0.38, 0.2

local function gold(text)
    return "|cffffd100" .. text .. "|r"
end

local gray = Style.Gray

local function hoursText(days)
    local h = days * 24
    if h < 1 then
        return "under an hour"
    elseif h < 48 then
        return string.format("%d h", math.floor(h + 0.5))
    end
    return string.format("%.1f days", days)
end

-- Over the plan's last steps, the casts that wait for a cooldown (and their posts): they're done
-- as each comes ready, not in sequence after the rest (the user, 7 Dec 2026).
PlanWindow.LATER = "Later, as each cooldown is ready (chat reminds you)"

--- One line per step, numbered, action words colored (UI/Style.lua), with the Later heading.
--- `travelMinutes` is the planned Blackwater round trip. Used for /fahp plans chat.
function PlanWindow.StepLines(plan, travelMinutes)
    local lines = {}
    local later = false
    for i, s in ipairs(plan.steps) do
        if s.later and not later then
            later = true
            lines[#lines + 1] = PlanWindow.LATER .. ":"
        end
        lines[#lines + 1] = string.format("%d. %s", i, Style.StepText(s, { travelMinutes = travelMinutes }))
    end
    return lines
end

--- The plan's name, and whether you follow it. Its input sits to the right (INPUTS), and on
--- Quickest and Deadline the Max risk button before it.
local function headerText(plan, following)
    local text = gold(plan.title)
    if following and ns.Plans.RISK_CAPPED[plan.kind] then -- shorter: the Max risk button takes room
        text = text .. gray(string.format("  |  following: %d of %d done", following.finished, following.total))
    elseif following then
        text = text .. gray(string.format("  |  following: %d of %d steps done", following.finished, following.total))
    end
    return text
end

--- Play time: "48 min", or "2 h 5 min" from an hour and a half on.
local function playTime(minutes)
    minutes = math.ceil(minutes)
    if minutes < 90 then
        return minutes .. " min"
    end
    return string.format("%d h %d min", math.floor(minutes / 60), minutes % 60)
end

--- The five figures under the header, as { label, value, key }; `key` finds the figure's caption
--- in `plan.notes`. The risk level sits in the label so the large value has room for its coins.
local function stats(plan)
    if plan.kind == "level" then
        local path = plan.path or { cost = 0, spend = 0, casts = 0, minutes = 0 }
        return {
            { path.cost >= 0 and "COST" or "MAKES", coins(math.abs(path.cost)), "cost" },
            { "UP FRONT", coins(path.spend), "upfront" },
            { "SKILL", string.format("%d to %d", path.from or 0, path.to or 0), "skill" }, -- a wide column: it was cut off
            { "CASTS", tostring(path.casts), "casts" },
            { "YOUR TIME", playTime(plan.minutes), "time" },
        }
    elseif plan.kind == "invest" then
        -- Recipes to buy: what they cost, what crafting with them nets a day, when that repays them.
        return {
            { "COST", coins(plan.capital), "cost" },
            { "PER DAY", coins(plan.perDay or 0), "perDay" },
            { "RISK  |c" .. (RISK_COLORS[plan.riskLevel] or "ffffffff") .. string.upper(plan.riskLevel) .. "|r",
                coins(plan.risk), "risk" },
            { "PAYS BACK", plan.payback and plan.payback > 0 and hoursText(plan.payback) or "-", "payback" },
            { "YOUR TIME", playTime(plan.minutes), "time" },
        }
    end
    return {
        { "PROFIT", coins(plan.profit), "profit" },
        { "RISK  |c" .. (RISK_COLORS[plan.riskLevel] or "ffffffff") .. string.upper(plan.riskLevel) .. "|r",
            coins(plan.risk), "risk" },
        { "CAPITAL", coins(plan.capital), "capital" },
        -- Today's: cooldown casts on later days are a minute or so each, when chat reminds you.
        { "YOUR TIME", playTime(plan.todayMinutes or plan.minutes), "time" },
        { "GOLD IN", hoursText(plan.goldDays or plan.days), "goldIn" }, -- sold, and AH gold through the mail
    }
end

--- A step's details for its tooltip: what the row leaves out.
local function detailLines(step, travelMinutes)
    if step.type == "collect" then
        -- A title, then one item per line: the whole list as the title ran off the screen (a
        -- tooltip's first line doesn't wrap; 3 Dec 2026, 194 items from the bank).
        local lines = { string.format("%s %d item%s from %s", Style.Action("collect"), step.qty,
            step.qty == 1 and "" or "s", Style.CollectPlace(step.where)) }
        local items = step.items or {}
        for i = 1, math.min(#items, 25) do
            lines[#lines + 1] = items[i].qty .. " x " .. Style.ItemText(items[i].itemId)
        end
        if #items > 25 then
            lines[#lines + 1] = gray(string.format("... and %d more", #items - 25))
        end
        return lines
    end
    local lines = { Style.StepText(step) }
    -- A recipe's figures get their own section, in two columns (the user, 13 Dec 2026: as one
    -- gray sentence they were hard to read). The buy's "about ... each" is in its first line.
    local recipe = step.type == "train" or ((step.type == "buy" or step.type == "vendorbuy") and step.teaches)
    if step.type == "learn" then
        lines[#lines + 1] = gray(Style.LearnHow(step))
    elseif step.type == "level" then
        for _, sg in ipairs(step.segments or {}) do
            lines[#lines + 1] = gray(string.format("%d-%d: %s, about %d casts", sg.from, sg.to,
                Style.RecipeName(sg.spellId, sg.itemId), sg.casts))
        end
        lines[#lines + 1] = gray("Casts are expected counts: luck changes them. The step follows your real skill.")
    elseif step.type == "rank" then
        local _, rule = Style.RankWhere(step)
        if rule.note then
            lines[#lines + 1] = gray(rule.note .. ".")
        end
        for _, it in ipairs(step.items or {}) do
            lines[#lines + 1] = gray(it.qty .. " x " .. Style.ItemText(it.itemId))
        end
        if step.costKnown == false then
            lines[#lines + 1] = gray("Its cost isn't known until you see it at the trainer; counted as nothing.")
        end
        lines[#lines + 1] = gray(string.format("Raises your %s maximum from %d to %d. Done when it has.",
            Style.ProfessionName(step.skillLine), step.from or 0, step.to))
    elseif step.type == "train" then
        lines[#lines + 1] = gray((step.npc and (step.npc .. (step.place and (" in " .. step.place) or ""))
            or ("Your " .. Style.ProfessionName(step.skillLine) .. " trainer")) .. " teaches it ("
            .. (step.listed and "its list price: reputation may lower it" or "cost as recorded there") .. ").")
    elseif step.type == "post" then
        lines[#lines + 1] = gray(string.format("Post for %d h. Below %s the sale loses money.", step.hours or 24,
            plainMoney(step.minPrice or 0)))
    elseif step.type == "vendor" then
        lines[#lines + 1] = gray("Any vendor buys it.")
    elseif step.type == "vendorbuy" and step.teaches then
        lines[#lines + 1] = gray(string.format("Sold by %s%s (%s)%s.", step.npc or "a vendor",
            step.place and (" in " .. step.place) or "", step.listed and "its list price: reputation may lower it"
            or "seen there", step.limited and "; limited stock" or ""))
    elseif step.type == "vendorbuy" then
        lines[#lines + 1] = gray("A reagent for a craft below." .. (step.npc and string.format(" Sold by %s%s (seen there).",
            step.npc, step.place and (" in " .. step.place) or "") or ""))
    elseif step.type == "craft" then
        local list = {}
        for _, r in ipairs(step.reagents or {}) do
            list[#list + 1] = r.need .. " x " .. Style.ItemText(r.itemId)
        end
        lines[#lines + 1] = gray("Reagents: " .. table.concat(list, ", ") .. ".")
        if step.tool and step.toolFor then
            lines[#lines + 1] = gray(string.format("A tool: %s needs it in your bags.", Style.RecipeName(step.toolFor)))
        elseif step.reagentFor then
            lines[#lines + 1] = gray(string.format("A reagent: leveling with %s uses them.",
                Style.RecipeName(step.reagentFor)))
        end
        lines[#lines + 1] = gray("Collect what you bought from the mailbox first. Each cast is counted.")
        if step.recurring then
            lines[#lines + 1] = gray(string.format("Cast once each time its %s cooldown ends; chat reminds you."
                .. " Its post opens as each cast makes something.", Style.Hours(step.cooldown)))
        end
    elseif step.type == "travel" then
        if step.estimated then
            -- The time itself is in the first line (it was said twice, 13 Dec 2026).
            lines[#lines + 1] = gray(string.format("Timed by Shortest Path Forever from %s when the plan was made."
                .. " Replan to time it from where you are.",
                (step.start or step.index == 1) and "where you stood" or "the stop before"))
        elseif step.where == "neutral" then
            lines[#lines + 1] = gray(string.format("%s. Round trip planned at %d min (/fahp set travel).",
                step.place or "Booty Bay, Gadgetzan or Everlook", travelMinutes or 0))
        end
    end
    -- A small gap before each section (the user, 13 Dec 2026: they ran together, on every tab).
    if step.risk then
        lines[#lines + 1] = Compat.TOOLTIP_GAP
        lines[#lines + 1] = Style.RiskLine(step.risk, step)
    end
    if recipe then
        lines[#lines + 1] = Compat.TOOLTIP_GAP
        lines[#lines + 1] = "Recipe:"
        for _, r in ipairs(Style.PaybackRows(step)) do
            lines[#lines + 1] = r
        end
    end
    -- Where else the recipe is learned (the data file's recipe sources; drops and quests are
    -- information only).
    local spellId = (step.type == "learn" or step.type == "train") and step.spellId or step.teaches
    local src = spellId and ns.Sources.Get(FAHP_Data, spellId)
    if src then
        lines[#lines + 1] = Compat.TOOLTIP_GAP
        lines[#lines + 1] = "Where it's learned:"
        for _, line in ipairs(ns.Sources.Describe(src, ns.Sources.SIDES[Compat.PlayerFaction() or ""],
            DataFile.FormatMoneyShort)) do
            lines[#lines + 1] = gray(line)
        end
    end
    return lines
end

--- A step's tooltip lines, for the step panel's collapsed rows too.
function PlanWindow.DetailLines(step)
    return detailLines(step, result and result.env and result.env.travelMinutes
        or ForeverAHPlannerDB.settings and ForeverAHPlannerDB.settings.travelMinutes)
end

--- The rows to draw: `fixed` ones above the scrolling list, then one per step (trip steps, "Go to
--- ...", span the row). Fixed: the Leveling tab's professions (click one to plan it), those that
--- can level before those that can't (under their own heading); only the
--- steps scroll (the user, 6 Dec 2026). Other tabs have no fixed rows.
local function rowsFor(steps, professions)
    local fixed, rows = {}, {}
    local cant = {}
    for _, line in ipairs(professions or {}) do
        if line.path then
            fixed[#fixed + 1] = { profession = line }
        else
            cant[#cant + 1] = line
        end
    end
    if #cant > 0 then
        fixed[#fixed + 1] = { heading = "Can't level now" }
        for _, line in ipairs(cant) do
            fixed[#fixed + 1] = { profession = line }
        end
    end
    -- No heading over the steps: the column labels start them (the user, 18 Dec 2026, removed "The way
    -- there").
    local later = false
    for _, s in ipairs(steps) do
        if s.later and not later then
            later = true
            rows[#rows + 1] = { heading = PlanWindow.LATER }
        end
        rows[#rows + 1] = { step = s }
    end
    return fixed, rows
end

--- A text cell of `row` where CELLS puts `key`.
local function cell(row, key)
    local c = CELLS[key]
    local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("LEFT", row, "LEFT", c[2], 0)
    fs:SetWidth(c[3])
    fs:SetJustifyH(c[1])
    fs:SetWordWrap(false)
    return fs
end

-- A money cell's coin slots, from its right edge: copper, then silver, each this wide (two digits
-- and a coin); gold takes the rest of the cell.
local COIN_SLOT = 26
-- The coins' height against the digits in a row's small text (Style.Coins' `y`): the default -2 sat
-- them below the numbers there (18 Dec 2026). Raise or lower by a unit if they're still off in game.
local ROW_COIN_Y = 0

--- A money cell of `row` where CELLS puts `key`: gold, silver and copper each right-aligned in a
--- slot of its own, so amounts down a column line up by coin (the user, 18 Dec 2026: 2s 3c above
--- 1s should put the silver under the silver). SetMoney(copper) fills the slots, zeros below the
--- largest coin included ("1g 0s 3c"); SetText(text)
--- writes plain text over the whole cell ("not seen", or "" to clear). `text` is what it shows,
--- as one string.
local function moneyCell(row, key)
    local c = CELLS[key]
    local m = { full = cell(row, key), slots = {}, text = "" }
    local right = c[2] + c[3]
    for i, unit in ipairs({ "c", "s", "g" }) do
        local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        local left = unit == "g" and c[2] or (right - i * COIN_SLOT)
        fs:SetPoint("LEFT", row, "LEFT", left, 0)
        fs:SetWidth(unit == "g" and (c[3] - 2 * COIN_SLOT) or COIN_SLOT)
        fs:SetJustifyH("RIGHT")
        fs:SetWordWrap(false)
        m.slots[unit] = fs
    end
    function m.SetText(self, text)
        self.full:SetText(text)
        for _, fs in pairs(self.slots) do
            fs:SetText("")
        end
        self.text = text
    end
    -- Every coin from the largest one in the amount down, zeros too (the user, 18 Dec 2026: "1g 0s 3c",
    -- "2s 0c"; a blank slot between coins looked odd).
    function m.SetMoney(self, copper)
        copper = math.floor(copper + 0.5)
        local amounts = { g = math.floor(copper / 10000), s = math.floor((copper % 10000) / 100), c = copper % 100 }
        local shown = {}
        local from = amounts.g > 0 and 1 or amounts.s > 0 and 2 or 3
        self.full:SetText("")
        for i, unit in ipairs({ "g", "s", "c" }) do
            local text = i >= from and (amounts[unit] .. unit) or nil
            self.slots[unit]:SetText(text and Style.Coins(text, ROW_COIN_Y) or "")
            shown[#shown + 1] = text
        end
        self.text = Style.Coins(table.concat(shown, " "))
    end
    return m
end

local function rowCells(row)
    for _, key in ipairs(ROW_CELLS) do
        row[key] = (key == "each" or key == "total") and moneyCell(row, key) or cell(row, key)
    end
    -- The highlight of a clicked step (stronger) and of the steps tied to it, over the stripe.
    row.sel = row:CreateTexture(nil, "BACKGROUND", nil, 1)
    row.sel:SetAllPoints()
    row.sel:SetColorTexture(HIGHLIGHT_COLOR[1], HIGHLIGHT_COLOR[2], HIGHLIGHT_COLOR[3], 0)
end

--- Shade the scrolling rows of the highlighted step and the steps tied to it (Plans.Related).
local function markHighlight()
    local steps = frame.shownSteps
    if highlight and highlight.steps ~= steps then
        highlight = nil
    end
    local related = highlight and ns.Plans.Related(steps, highlight.index) or {}
    for _, row in ipairs(frame.rows) do
        local s = row.entry and row.entry.step
        local alpha = 0
        if s and highlight and s.index == highlight.index then
            alpha = HIGHLIGHT_ALPHA
        elseif s and related[s.index] then
            alpha = RELATED_ALPHA
        end
        row.sel:SetColorTexture(HIGHLIGHT_COLOR[1], HIGHLIGHT_COLOR[2], HIGHLIGHT_COLOR[3], alpha)
        -- The stripe would show through and make striped rows' highlight paler (the user, 13 Dec 2026).
        if alpha > 0 then
            row.stripe:Hide()
        else
            row.stripe:Show()
        end
    end
end

--- Fill a row: a step (with its followed status when `run` is given) or a heading.
local function fillRow(row, entry, run, current)
    local s = entry.step
    for _, k in ipairs(ROW_CELLS) do
        row[k]:SetText("")
    end
    row:SetAlpha(1)
    row.entry = entry
    row.heading:SetPoint("LEFT", row, "LEFT", 18, 0)
    if entry.profession then
        local p = entry.profession
        row.mark:SetText(p.selected and ICON_CURRENT or "")
        local text = string.format("%s %d / %d: %s", p.name, p.rank or 0, p.max or 0, p.text or "")
        row.heading:SetText(p.path and text or gray(text))
        return
    elseif not s then
        row.heading:SetText(gold(string.upper(entry.heading)))
        return
    end
    if run then
        if s.status == "done" then
            row.mark:SetText(ICON_DONE)
            row:SetAlpha(0.5)
        elseif s.status == "skipped" then
            row:SetAlpha(0.35)
        elseif current == s.index then
            row.mark:SetText(ICON_CURRENT)
        end
    end
    row.num:SetText(gray(tostring(s.index)))
    if s.type == "travel" then
        row.heading:SetPoint("LEFT", row, "LEFT", 46, 0)
        local time = (s.estimated or (s.detour and (s.unknown or not s.place))) and Style.TravelTime(s)
        row.heading:SetText(Style.TravelText(s) .. (time and gray("  " .. time) or "")
            .. (s.status == "skipped" and gray("  skipped") or ""))
        return
    end
    row.action:SetText(s.type == "rank" and Style.RankAction(s) or Style.Action(s.type))
    if s.type == "rank" then
        row.item:SetText(string.format("%s %s", Style.RankName(s), gray("to " .. s.to)))
    elseif s.type == "level" then
        row.item:SetText(string.format("%s %d to %d", Style.ProfessionName(s.skillLine), s.from, s.to))
    elseif s.type == "learn" or s.type == "train" then
        row.item:SetText(Style.RecipeName(s.spellId, s.type == "learn" and s.itemId or nil)
            .. (s.type == "train" and gray("  " .. (s.npc and ("from " .. s.npc)
                or ("at your " .. Style.ProfessionName(s.skillLine) .. " trainer"))) or ""))
    elseif s.type == "collect" then
        row.item:SetText(string.format("%d item%s from %s", s.qty, s.qty == 1 and "" or "s",
            Style.CollectPlace(s.where)))
    elseif s.type == "craft" and s.castNo then
        -- One cast of a cooldown recipe cast several times: which one.
        row.item:SetText(string.format("%d x %s %s", s.qty, Style.ItemText(s.itemId),
            gray(string.format("cast %d of %d", s.castNo, s.casts))))
    elseif s.type == "vendorbuy" then
        -- Bought from a vendor, not the AH: said on the row (it was only in the tooltip).
        row.item:SetText(string.format("%d x %s %s", s.qty, Style.ItemText(s.itemId),
            gray("from " .. (s.npc or "a vendor"))))
    else
        row.item:SetText(string.format("%d x %s", s.qty, Style.ItemText(s.itemId)))
    end
    local each, total = Style.StepPrice(s)
    if each and (s.qty or 1) > 1 then -- one unit: its total says it
        row.each:SetMoney(each)
    end
    if s.type == "rank" and s.costKnown == false then
        row.total:SetText(gray("not seen"))
    elseif total then
        row.total:SetMoney(total)
    end
    if s.risk then
        row.risk:SetText(Style.RiskTag(s.risk.level))
    end
    if s.status == "skipped" then
        row.extra:SetText(gray("skipped"))
    elseif (s.type == "buy" or s.type == "train" or (s.type == "vendorbuy" and s.teaches)) and s.payback then
        row.extra:SetText(gray(string.format("%d d back", math.ceil(s.payback)))) -- a recipe: its payback
    elseif s.type == "post" then
        row.extra:SetText(gray((s.hours or 24) .. " h"))
    elseif s.type == "rank" then
        row.extra:SetText(gray(s.how == "book" and s.where == "vendor" and "vendor" or s.how))
    elseif s.type == "level" then
        row.extra:SetText(gray(Style.LevelCasts(s) .. " casts"))
    elseif s.type == "craft" and s.cooldown then
        -- Waiting for its cooldown: when it's ready; else how often it comes back.
        row.extra:SetText(Style.WaitText(s) or gray(Style.Hours(s.cooldown) .. " cd"))
    end
end

local function onRowEnter(row)
    local entry = row.entry
    if entry and entry.profession then
        local p = entry.profession
        Compat.ShowTooltip(row, nil, { p.name, p.text or "", Style.Yellow(p.selected and "Planned below."
            or ("Click: plan leveling " .. p.name .. ".")) })
        return
    end
    if not (entry and entry.step) then
        return
    end
    local lines = detailLines(entry.step, result and result.env and result.env.travelMinutes)
    if not row.followed then
        lines[#lines + 1] = Compat.TOOLTIP_GAP
        lines[#lines + 1] = Style.Yellow("Follow this plan to track its steps.")
    end
    Compat.ShowTooltip(row, entry.step.itemId, lines)
end

--- Highlight step `index` and the steps tied to it; the highlighted step again clears it.
local function toggleHighlight(index)
    if highlight and highlight.index == index then
        highlight = nil
    else
        highlight = { steps = frame.shownSteps, index = index }
    end
    markHighlight()
end

--- The menu a right-click on step row `row` opens (more entries may come).
function PlanWindow.RowMenuItems(row)
    local step = row.entry and row.entry.step
    local lit = highlight and highlight.index == step.index
    return {
        { text = lit and "Clear the highlight" or "Highlight related steps",
            onClick = function() toggleHighlight(step.index) end },
        { text = row.followed and "Open in the step panel" or "Open in the step panel (Follow this plan first)",
            enabled = row.followed == true, onClick = function() ns.StepPanel.ShowStep(step.index) end },
        { text = step.status == "skipped" and "Undo the skip" or "Mark not done",
            enabled = row.followed == true and step.status ~= nil and step.status ~= "todo",
            onClick = function() ns.StepPanel.Undo(step.index) end },
    }
end

local function onRowClick(row, button)
    local entry = row.entry
    if button == "RightButton" then
        if entry and entry.step and not Compat.ContextMenu(row, PlanWindow.RowMenuItems(row)) and row.followed then
            ns.StepPanel.ShowStep(entry.step.index) -- no menus in this client: open it, as before
        end
        return
    end
    if entry and entry.profession then
        if not entry.profession.selected then
            ns.SelectLevelProfession(entry.profession.skillLine)
            PlanWindow.Refresh()
        end
        return
    end
    if not (entry and entry.step) then
        return
    end
    -- Shift-click links the item, as in your bags.
    if Compat.ShiftDown() and entry.step.itemId then
        Compat.InsertItemLink(entry.step.itemId)
        return
    elseif Compat.ShiftDown() and entry.step.type == "train" and entry.step.spellId then
        Compat.InsertLink(Compat.SpellLink(entry.step.spellId)) -- a trainer's recipe has no item
        return
    end
    if row.followed then
        ns.StepPanel.ShowStep(entry.step.index)
    else
        Compat.Print("Follow this plan (the Follow button) to track its steps.")
    end
end

--- Row `i` of the scrolling list, or with `fixed` of the fixed rows above it, made on first use.
local function getRow(i, fixed)
    local list, parent = frame.rows, frame.content
    if fixed then
        list, parent = frame.fixedRows, frame.fixed
    end
    local row = list[i]
    if not row then
        row = CreateFrame("Button", nil, parent)
        row:SetSize(WIDTH - 52, ROW_HEIGHT)
        row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetAllPoints()
        stripe:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0)
        row.stripe = stripe
        rowCells(row)
        row:SetScript("OnEnter", onRowEnter)
        row:SetScript("OnLeave", Compat.HideTooltip)
        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        row:SetScript("OnClick", onRowClick)
        list[i] = row
    end
    return row
end

local nameRetries = 0
local render

--- Whether `following` (StepPanel.Following) is the plan the selected tab shows. On the Leveling
--- tab it must also be the profession picked there: picking another shows that one's plan.
local function isFollowed(following, plan)
    if not (following and following.kind == selected) then
        return false
    end
    if selected ~= "level" then
        return true
    end
    local followed
    for _, st in ipairs(following.steps) do
        followed = followed or st.skillLine
    end
    return plan ~= nil and followed == plan.skillLine
end

--- The plan the selected tab shows, from the last build.
local function shownPlan()
    return result and result.plans and result.plans[selected]
end

--- Some item names hadn't loaded: redraw shortly. The client's GET_ITEM_INFO_RECEIVED usually
--- triggers this, but in game some names stayed "item N" without it (2 Dec 2026).
local function retryNames(steps)
    for _, s in ipairs(steps) do
        if s.itemId and not Compat.ItemName(s.itemId) then
            if nameRetries < NAME_RETRIES then
                nameRetries = nameRetries + 1
                Compat.After(1, function()
                    render()
                end)
            end
            return
        end
    end
end

local function renderRows(steps, following, professions)
    local fixed, rows = rowsFor(steps, professions)
    local current = following and following.current
    for i, entry in ipairs(fixed) do
        local row = getRow(i, true)
        fillRow(row, entry, following and following.run, current)
        row:Show()
    end
    for i = #fixed + 1, #frame.fixedRows do
        frame.fixedRows[i]:Hide()
    end
    -- The column labels, then the scrolling list, start under the fixed rows.
    local top = ROWS_TOP + #fixed * ROW_HEIGHT + (#fixed > 0 and 4 or 0)
    if frame.scrollTop ~= top then
        frame.scrollTop = top
        frame.columns:ClearAllPoints()
        frame.columns:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -top)
        frame.scroll:ClearAllPoints()
        frame.scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -(top + COLUMNS_HEIGHT))
        frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -32, FOOTER_TOP)
        frame.scroll:SetVerticalScroll(0)
    end
    if #rows > 0 then
        frame.columns:Show()
    else
        frame.columns:Hide()
    end
    for i, entry in ipairs(rows) do
        local row = getRow(i)
        row.followed = following ~= nil
        fillRow(row, entry, following and following.run, current)
        row:Show()
    end
    for i = #rows + 1, #frame.rows do
        frame.rows[i]:Hide()
    end
    frame.empty:SetText(#steps == 0 and gray("No steps.") or "")
    frame.content:SetHeight(math.max(1, #rows * ROW_HEIGHT))
    frame.shownSteps = steps
    markHighlight()
    retryNames(steps)
end

--- The selected plan tab glows, with white text and a gold bar under it; disabled it looked
--- switched off (the user, 15 Dec 2026). The gear, selected, is disabled: its "open" look.
local function markTabs()
    local mark = frame.tabMark
    mark:Hide()
    for kind, tab in pairs(frame.tabs) do
        local on = kind == selected
        if kind == SETTINGS_TAB then
            tab:SetEnabled(not on)
        elseif on then
            tab:LockHighlight()
            tab:SetNormalFontObject("GameFontHighlight")
            mark:ClearAllPoints()
            mark:SetPoint("TOPLEFT", tab, "BOTTOMLEFT", 6, 1)
            mark:SetPoint("TOPRIGHT", tab, "BOTTOMRIGHT", -6, 1)
            mark:Show()
        else
            tab:UnlockHighlight()
            tab:SetNormalFontObject("GameFontNormal")
        end
    end
end

-- A "Level to" value you entered, shown in the box until the plans built with it are in (the
-- last plans' target would put the old number back while they build).
local enteredTarget

--- Draw the plan the selected tab shows, from `result`.
local function drawPlan()
    markTabs()
    local input = INPUTS[selected]
    local capped = ns.Plans.RISK_CAPPED[selected]
    if capped then
        frame.risk:SetText("Max risk: " .. Style.RiskTag(ns.GetRiskCap(selected)))
        frame.risk:Show()
    else
        frame.risk:Hide()
    end
    frame.header:SetWidth(capped and (WIDTH - 360) or (WIDTH - 230)) -- room for the Max risk button
    frame.inputLabel:SetText(gray(input.label))
    frame.inputUnit:SetText(gray(input.unit))
    local plan = result.plans and result.plans[selected]
    if not frame.input:HasFocus() then -- don't overwrite what you're typing
        local value = ns.GetSetting(input.setting)
        if selected == "level" then
            -- The skill planned to: 0 means "its maximum", and a target saved for another
            -- profession (the setting is account-wide) or below the skill now isn't used.
            value = enteredTarget or plan and plan.target or value
        end
        frame.input:SetText(tostring(value))
    end
    local following = ns.StepPanel.Following()
    local followingThis = isFollowed(following, plan)
    frame.follow:SetText(followingThis and "Stop" or "Follow")
    frame.follow:SetEnabled(followingThis or (plan ~= nil and #plan.steps > 0))
    if not result.plans then
        frame.header:SetText("|cffff5555" .. result.error .. "|r")
        for _, st in ipairs(frame.stats) do
            st.label:SetText("")
            st.value:SetText("")
            st.note:SetText("")
        end
        frame.riskBanner:Hide()
        renderRows({}, nil)
        frame.footer:SetText("")
        return
    end
    frame.header:SetText(headerText(plan, followingThis and following or nil))
    local figures = (#plan.actions > 0 or plan.path) and stats(plan) or {}
    for i, st in ipairs(frame.stats) do
        st.label:SetText(figures[i] and Style.Gray(figures[i][1]) or "")
        st.value:SetText(figures[i] and figures[i][2] or "")
        st.note:SetText(figures[i] and (plan.notes or {})[figures[i][3]] or "")
    end
    frame.riskBanner.label:SetText("|cffff8020!|r  " .. plan.mainRisk)
    frame.riskBanner:Show()
    -- The tab you follow lists the steps you're following (with anything a replan kept).
    renderRows(followingThis and following.steps or plan.steps, followingThis and following or nil, plan.professions)
    frame.footer:SetText(gray(result.footer))
end

--- The frames only the plan tabs show (the Settings tab hides them).
local function showPlanParts(shown)
    for _, part in ipairs(frame.planParts) do
        if shown then
            part:Show()
        else
            part:Hide()
        end
    end
end

--- Draw the Settings tab from the saved settings (a box being typed in keeps what's typed).
local function drawSettings()
    markTabs()
    showPlanParts(false)
    frame.spinner:Hide()
    frame.settings:Show()
    frame.header:SetWidth(WIDTH - 32)
    frame.header:SetText(gold("Settings") .. gray("  |  new plans use them; Replan the plan you follow"))
    for _, w in ipairs(frame.settings.widgets) do
        local spec = w.spec
        if spec.status then
            local ok, version = Compat.TravelAvailable()
            if ok then
                w.text:SetText(gray(string.format("Shortest Path Forever%s: plans start at the AH nearest you.",
                    version and (" " .. version) or "")))
                w.link:Hide()
            else
                w.text:SetText(gray("Not installed. Get Shortest Path Forever:"))
                w.link:SetText(Compat.TRAVEL_URL)
                w.link:Show()
            end
        elseif spec.number and not w.input:HasFocus() then
            w.input:SetText(tostring(ns.GetSetting(spec.number)))
        elseif spec.toggle then
            w.check:SetChecked(ns.GetToggle(spec.toggle))
        elseif spec.quiet then
            w.check:SetChecked(spec.quiet == "silent" and ns.SilentChat() or spec.quiet == "quiet" and ns.QuietChat())
        elseif spec.stepOption then
            w.check:SetChecked(ns.GetStepOption(spec.stepOption))
        elseif spec.opacity then
            local percent = ns.GetOpacity(spec.opacity)
            w.slider:SetValue(percent)
            w.value:SetText(percent .. "%")
        elseif spec.nextSteps then
            w.slider:SetValue(ns.GetNextSteps())
            w.value:SetText(tostring(ns.GetNextSteps()))
        end
        -- Dimmed while it has no effect: its toggle off, or all chat hidden.
        local dim = (spec.needs and not ns.GetToggle(spec.needs)) or (spec.dimmedBy == "silent" and ns.SilentChat())
        w.row:SetAlpha(dim and 0.45 or 1)
    end
    frame.footer:SetText(result and result.footer and gray(result.footer) or "")
end

render = function()
    if not frame or not frame:IsShown() then
        return
    end
    if selected == SETTINGS_TAB then
        drawSettings()
        return
    end
    frame.settings:Hide()
    showPlanParts(true)
    -- While plans build a slice at a time (ns.BuildPlansSliced), the spinner turns over the rows,
    -- which stay dimmed (the last plans, if any), and Follow and Replan wait.
    local planning = ns.PlansBuilding()
    if result then
        drawPlan()
    else
        -- No plans yet (the first build): only the tabs, the spinner and the buttons. An empty
        -- input, Max risk button, figures panel and scroll bar looked broken (the user, 18 Dec 2026).
        markTabs()
        for _, part in ipairs({ frame.input, frame.inputLabel, frame.inputUnit, frame.risk, frame.statsPanel,
            frame.riskBanner, frame.fixed, frame.columns, frame.scroll }) do
            part:Hide()
        end
        frame.header:SetWidth(WIDTH - 32)
        frame.header:SetText(gold(TAB_LABELS[selected] or "") .. gray("  |  building your plans"))
        renderRows({}, nil)
        frame.empty:SetText("")
    end
    if planning then
        -- Over the dimmed rows on a replan; mid-window on the first build, with nothing above it.
        frame.spinner:ClearAllPoints()
        if result then
            frame.spinner:SetPoint("CENTER", frame.scroll, "CENTER", 0, 20)
            frame.spinner.note:Hide()
        else
            frame.spinner:SetPoint("CENTER", frame, "CENTER", 0, 10)
            frame.spinner.note:Show()
        end
        frame.spinner:Show()
        frame.content:SetAlpha(0.35)
        frame.fixed:SetAlpha(0.35)
        frame.follow:Disable()
        frame.refresh:Disable()
    else
        frame.spinner:Hide()
        frame.content:SetAlpha(1)
        frame.fixed:SetAlpha(1)
        frame.refresh:Enable()
    end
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

-- The Max risk menu's lines.
local RISK_HELP = {
    low = "risk under 10% of a step's profit",
    medium = "risk under 25% of a step's profit",
    high = "any risk",
}

--- Set the shown plan's Max risk and rebuild the plans.
local function setRisk(level)
    local ok, message = ns.SetRiskCap(selected, level)
    if not ok then
        Compat.Print(message)
    end
    PlanWindow.Refresh()
end

--- The Max risk menu under `owner`, left edges aligned (at the cursor it sat off to the side,
--- the user, 7 Dec 2026), a second click closing it: one radio button per level (the game's own, the current one filled;
--- a "> " mark looked cheap, the user, 6 Dec 2026). Without a menu API a click moves to the
--- next level instead.
function PlanWindow.RiskMenu(owner)
    local levels = ns.Plans.RISK_LEVELS
    local current = ns.GetRiskCap(selected)
    local items = {}
    for _, level in ipairs(levels) do
        items[#items + 1] = { text = Style.RiskTag(level) .. gray("  " .. RISK_HELP[level]), radio = true,
            selected = level == current, onClick = function() setRisk(level) end }
    end
    if not Compat.ContextMenu(owner, items, true) then
        for i, level in ipairs(levels) do
            if level == current then
                setRisk(levels[i % #levels + 1])
                return
            end
        end
        setRisk("high")
    end
end

--- Save what's typed in the plan's input box, if it changed. A bad value is reported and left
--- unsaved (the box shows the saved value again on the next redraw).
local function applyInput()
    local setting = INPUTS[selected].setting
    local typed = tonumber(frame.input:GetText())
    if typed == ns.GetSetting(setting) then
        return
    end
    local ok, message = ns.SetSetting(setting, typed)
    if not ok then
        Compat.Print(message)
    elseif setting == "levelto" then
        enteredTarget = ns.GetSetting(setting) -- raised to the next point when at or below your skill
        if enteredTarget ~= typed then
            ns.Notice(message)
        end
    end
end

--- A setting changed on the Settings tab: rebuild the plans in the background (they'll be ready
--- on the plan tabs) and redraw.
local function settingChanged()
    PlanWindow.Refresh()
end

--- A number box for setting `name`: Enter or leaving the box saves it (like the plan input),
--- Escape puts the saved value back.
local function settingInput(parent, name)
    local input = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    input:SetSize(56, 20)
    input:SetAutoFocus(false)
    input:SetNumeric(true)
    input:SetMaxLetters(7)
    local cancelled = false
    input:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)
    input:SetScript("OnEscapePressed", function(self)
        cancelled = true
        self:ClearFocus()
    end)
    input:SetScript("OnEditFocusLost", function(self)
        local typed = tonumber(self:GetText())
        if not cancelled and typed ~= ns.GetSetting(name) then
            local ok, message = ns.SetSetting(name, typed)
            if not ok then
                Compat.Print(message)
            end
        end
        cancelled = false
        settingChanged()
    end)
    return input
end

--- The Settings tab's panel (SETTING_ROWS): label, control, gray note per row.
function PlanWindow.CreateSettings(f)
    -- A scroll frame like the plan rows' (UIPanelScrollFrameTemplate: the bar, the mouse wheel),
    -- its rows on a child as tall as they are.
    local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -84)
    scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -32, FOOTER_TOP)
    local panel = CreateFrame("Frame", nil, scroll)
    panel:SetSize(SETTINGS_WIDTH, 1)
    scroll:SetScrollChild(panel)
    scroll.widgets = {}
    local y = 0
    for _, spec in ipairs(SETTING_ROWS) do
        if spec.heading then
            local h = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            h:SetPoint("TOPLEFT", panel, "TOPLEFT", 2, -y - 6)
            h:SetText(spec.heading)
            y = y + SETTING_HEADING_HEIGHT
        else
            local row = CreateFrame("Frame", nil, panel)
            row:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -y)
            row:SetSize(SETTINGS_WIDTH, SETTING_ROW_HEIGHT)
            local label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            label:SetPoint("LEFT", row, "LEFT", 14, 0)
            label:SetText(spec.label)
            local w = { spec = spec, row = row }
            local control
            if spec.status then
                -- Status text, and while it isn't installed a box holding the link to copy.
                local text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                text:SetPoint("LEFT", row, "LEFT", 210, 0)
                text:SetJustifyH("LEFT")
                text:SetText("")
                local link = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
                link:SetSize(SETTINGS_WIDTH - 420 - 8, 20)
                link:SetPoint("LEFT", row, "LEFT", 420, 0)
                link:SetAutoFocus(false)
                local function keep(self)
                    self:SetText(Compat.TRAVEL_URL)
                    self:HighlightText()
                end
                link:SetScript("OnTextChanged", function(self, typed)
                    if typed then
                        keep(self)
                    end
                end)
                link:SetScript("OnEditFocusGained", keep)
                link:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
                link:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
                Style.Tooltip(link, "Shortest Path Forever", "Click, then Ctrl+C to copy the link. With it"
                    .. " installed, plans count real travel times and start at the auction house nearest you.")
                w.text, w.link = text, link
            elseif spec.number then
                control = settingInput(row, spec.number)
                control:SetPoint("LEFT", row, "LEFT", 210, 0)
                local unit = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                unit:SetPoint("LEFT", control, "RIGHT", 4, 0)
                unit:SetText(gray(spec.unit))
                w.input = control
                local _, def = ns.GetSetting(spec.number)
                Style.Tooltip(control, spec.label, def.help .. ". Press Enter to apply.")
            elseif spec.quiet then
                -- Not a plan input: saved at once, no replan.
                control = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
                control:SetSize(24, 24)
                control:SetPoint("LEFT", row, "LEFT", 204, 0)
                control:SetScript("OnClick", function(self)
                    local set = spec.quiet == "silent" and ns.SetSilentChat or ns.SetQuietChat
                    set(self:GetChecked() and true or false)
                    settingChanged() -- redraws: the other chat row dims while all is hidden
                end)
                w.check = control
                if spec.quiet == "silent" then
                    Style.Tooltip(control, spec.label, "On: the addon says nothing in chat, not even replies to"
                        .. " /fahp commands, errors or cooldown reminders (/fahp debug output still shows).")
                else
                    Style.Tooltip(control, spec.label, "On: the addon doesn't say what it does on its own in chat"
                        .. " (steps done, the next step, trainers and AHs recorded, old data at login). Replies to"
                        .. " /fahp commands, errors, and cooldown reminders still show.")
                end
            elseif spec.stepOption then
                control = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
                control:SetSize(24, 24)
                control:SetPoint("LEFT", row, "LEFT", 204, 0)
                control:SetScript("OnClick", function(self)
                    ns.SetStepOption(spec.stepOption, self:GetChecked() and true or false)
                end)
                w.check = control
                Style.Tooltip(control, spec.label, spec.note)
            elseif spec.opacity then
                -- The window's background, changed as you drag (text and buttons stay solid).
                control = CreateFrame("Slider", nil, row, "UISliderTemplate")
                control:SetSize(OPACITY_SLIDER_WIDTH, 17)
                control:SetPoint("LEFT", row, "LEFT", 212, 0)
                control:SetMinMaxValues(ns.OPACITY_MIN, 100)
                control:SetValueStep(5)
                control:SetObeyStepOnDrag(true)
                local value = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                value:SetPoint("LEFT", control, "RIGHT", 8, 0)
                value:SetText("")
                control:SetScript("OnValueChanged", function(_, v)
                    v = math.floor(v + 0.5)
                    value:SetText(v .. "%")
                    if v ~= ns.GetOpacity(spec.opacity) then
                        ns.SetOpacity(spec.opacity, v)
                    end
                end)
                w.slider, w.value = control, value
                Style.Tooltip(control, spec.label, "How solid its background is: drag left to see the game through"
                    .. " it. Text and buttons stay solid.")
            elseif spec.nextSteps then
                control = CreateFrame("Slider", nil, row, "UISliderTemplate")
                control:SetSize(STEPS_SLIDER_WIDTH, 17)
                control:SetPoint("LEFT", row, "LEFT", 212, 0)
                control:SetMinMaxValues(0, ns.NEXT_STEPS_MAX)
                control:SetValueStep(1)
                control:SetObeyStepOnDrag(true)
                local value = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                value:SetPoint("LEFT", control, "RIGHT", 6, 0)
                value:SetText("")
                control:SetScript("OnValueChanged", function(_, v)
                    v = math.floor(v + 0.5)
                    value:SetText(tostring(v))
                    if v ~= ns.GetNextSteps() then
                        ns.SetNextSteps(v)
                    end
                end)
                w.slider, w.value = control, value
                Style.Tooltip(control, spec.label, "The step panel lists this many of the steps after the current"
                    .. " one; click one to open it. 0 shows the current step alone.")
            else
                control = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
                control:SetSize(24, 24)
                control:SetPoint("LEFT", row, "LEFT", 204, 0)
                control:SetScript("OnClick", function(self)
                    ns.SetToggle(spec.toggle, self:GetChecked() and true or false)
                    settingChanged()
                end)
                w.check = control
                local _, def = ns.GetToggle(spec.toggle)
                Style.Tooltip(control, spec.label, "On: " .. def.help .. ".")
            end
            if spec.note then
                local note = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                note:SetPoint("LEFT", row, "LEFT", 300, 0)
                note:SetWidth(SETTINGS_WIDTH - 300 - 8)
                note:SetJustifyH("LEFT")
                note:SetText(gray(spec.note))
            end
            scroll.widgets[#scroll.widgets + 1] = w
            y = y + SETTING_ROW_HEIGHT
        end
    end
    panel:SetHeight(y)
    scroll:Hide()
    return scroll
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

    -- The step panel, as a small Steps button in the title bar's left corner (the panel has Plans).
    Style.TitleButton(f, "Steps", "Open or close the step panel.", function()
        ns.StepPanel.ToggleShown()
    end)

    f.tabs = {}
    local x = 12
    -- The plans' tabs share the window's width beside the Settings gear at the end (since 7 Dec
    -- 2026; there were six at 95 px).
    local kinds = {}
    for _, kind in ipairs(ns.Plans.ORDER) do
        kinds[#kinds + 1] = kind
    end
    kinds[#kinds + 1] = SETTINGS_TAB
    local plans = #ns.Plans.ORDER
    local gearLeft = WIDTH + SETTINGS_TAB_RIGHT - SETTINGS_TAB_SIZE
    local tabWidth = math.min(140, math.floor((gearLeft - SETTINGS_TAB_GAP - 12 - 4 * (plans - 1)) / plans))
    for _, kind in ipairs(kinds) do
        local tab
        local width = tabWidth
        if kind == SETTINGS_TAB then
            tab = CreateFrame("Button", nil, f)
            tab:SetSize(SETTINGS_TAB_SIZE, SETTINGS_TAB_SIZE)
            tab:SetPoint("TOPRIGHT", f, "TOPRIGHT", SETTINGS_TAB_RIGHT, SETTINGS_TAB_TOP)
            tab:SetNormalAtlas(string.format(SETTINGS_ATLAS, ""))
            tab:SetPushedAtlas(string.format(SETTINGS_ATLAS, "pressed-"))
            tab:SetHighlightAtlas(string.format(SETTINGS_ATLAS, "hover-"), "BLEND")
            tab:SetDisabledAtlas(string.format(SETTINGS_ATLAS, "open-"))
            tab.isSettingsTab = true
            Style.Tooltip(tab, TAB_LABELS[kind], "Settings for every plan: play session, gold to tie up, minimum"
                .. " profit, Blackwater travel, workstations, whether to use your bank and bags; chat messages"
                .. " and window opacity.")
        else
            tab = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
            tab:SetSize(width, 22)
            tab:SetPoint("TOPLEFT", f, "TOPLEFT", x, -30)
            tab:SetText(TAB_LABELS[kind])
        end
        tab:SetScript("OnClick", function()
            selected = kind
            render()
        end)
        f.tabs[kind] = tab
        x = x + width + 4
    end
    local tabMark = f:CreateTexture(nil, "OVERLAY")
    tabMark:SetHeight(2)
    tabMark:SetColorTexture(HIGHLIGHT_COLOR[1], HIGHLIGHT_COLOR[2], HIGHLIGHT_COLOR[3], 0.9)
    tabMark:Hide()
    f.tabMark = tabMark

    local header = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -62)
    header:SetWidth(WIDTH - 230)
    header:SetJustifyH("LEFT")
    header:SetWordWrap(false)
    f.header = header

    -- The plan's input (goal, window, cap, session): Enter applies it and rebuilds the plans.
    local unit = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    unit:SetPoint("TOPRIGHT", f, "TOPRIGHT", -16, -64)
    unit:SetWidth(30)
    unit:SetJustifyH("LEFT")
    f.inputUnit = unit
    local input = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    input:SetSize(64, 20)
    input:SetPoint("RIGHT", unit, "LEFT", -4, 0)
    input:SetAutoFocus(false)
    input:SetNumeric(true)
    input:SetMaxLetters(7)
    -- Enter, or leaving the box (clicking Replan, Follow or anywhere else), applies what you
    -- typed; Escape puts the saved value back. Clicking a button takes the focus away before its
    -- click runs, so applying on focus loss is what makes Replan use a value typed without Enter.
    input:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)
    local cancelled = false
    input:SetScript("OnEscapePressed", function(self)
        cancelled = true
        self:ClearFocus()
    end)
    input:SetScript("OnEditFocusLost", function()
        if not cancelled then
            applyInput()
        end
        cancelled = false
        PlanWindow.Refresh() -- the plans' cache key includes the settings; shows the saved value
    end)
    input:SetScript("OnEnter", function(self)
        local _, def = ns.GetSetting(INPUTS[selected].setting)
        Compat.ShowTooltip(self, nil, { INPUTS[selected].label, def.help .. ". Press Enter to apply." })
    end)
    input:SetScript("OnLeave", Compat.HideTooltip)
    f.input = input
    local inputLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    inputLabel:SetPoint("RIGHT", input, "LEFT", -8, 0)
    f.inputLabel = inputLabel

    -- Quickest and Deadline: the highest risk a step may have (the user's request, 6 Dec 2026,
    -- in place of the low-risk and gold-per-hour plans). Clicking opens a menu of the levels.
    local risk = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    risk:SetSize(112, 20)
    risk:SetPoint("RIGHT", inputLabel, "LEFT", -10, 0)
    risk:SetNormalFontObject("GameFontNormalSmall")
    risk:SetHighlightFontObject("GameFontHighlightSmall")
    risk:SetScript("OnClick", function(self)
        PlanWindow.RiskMenu(self)
    end)
    Style.Tooltip(risk, "Max risk", "The highest risk any step of this plan may have. A step's risk is what its"
        .. " sale could lose against its profit: low under 10%, medium under 25%, high above (the rows' risk"
        .. " column). Vendor sales always qualify.")
    f.risk = risk

    -- Five figures in a row, small gray label over a large value, on a darker panel in equal
    -- columns split by thin rules (15 Dec 2026; the amounts had wider columns, which crowded
    -- the last two against the edge). Its first label lines up with the header.
    local statsPanel = CreateFrame("Frame", nil, f)
    statsPanel:SetPoint("TOPLEFT", f, "TOPLEFT", STATS_LEFT, -STATS_TOP)
    statsPanel:SetSize(STATS_COLUMN * 5, STATS_HEIGHT)
    local statsBg = statsPanel:CreateTexture(nil, "BACKGROUND")
    statsBg:SetAllPoints()
    statsBg:SetColorTexture(0, 0, 0, 0.3)
    for _, edge in ipairs({ "TOP", "BOTTOM" }) do
        local line = statsPanel:CreateTexture(nil, "BORDER")
        line:SetHeight(1)
        line:SetPoint(edge .. "LEFT", statsPanel, edge .. "LEFT", 0, 0)
        line:SetPoint(edge .. "RIGHT", statsPanel, edge .. "RIGHT", 0, 0)
        line:SetColorTexture(1, 1, 1, 0.1)
    end
    f.stats = {}
    for i = 1, 5 do
        local left = (i - 1) * STATS_COLUMN
        if i > 1 then
            local rule = statsPanel:CreateTexture(nil, "BORDER")
            rule:SetWidth(1)
            rule:SetPoint("TOPLEFT", statsPanel, "TOPLEFT", left, -7)
            rule:SetPoint("BOTTOMLEFT", statsPanel, "BOTTOMLEFT", left, 7)
            rule:SetColorTexture(1, 1, 1, 0.12)
        end
        local label = statsPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("TOPLEFT", statsPanel, "TOPLEFT", left + 6, -6)
        local value = statsPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
        value:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -2)
        value:SetWidth(STATS_COLUMN - 10)
        value:SetJustifyH("LEFT")
        value:SetWordWrap(false)
        -- What the figure means for this plan, in gray (`plan.notes`; once a line of "+" strengths).
        local note = statsPanel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        note:SetPoint("TOPLEFT", value, "BOTTOMLEFT", 0, -2)
        note:SetWidth(STATS_COLUMN - 10)
        note:SetJustifyH("LEFT")
        note:SetWordWrap(false)
        f.stats[i] = { label = label, value = value, note = note }
    end
    f.statsPanel = statsPanel

    -- The plan's main risk on one line, an orange bar like the step panel's amber one (the user,
    -- 19 Dec 2026); its tooltip has the whole of it and what it counted (`plan.riskDetail`).
    local riskBanner = CreateFrame("Frame", nil, f)
    riskBanner:SetPoint("TOPLEFT", statsPanel, "BOTTOMLEFT", 0, -BANNER_GAP)
    riskBanner:SetPoint("TOPRIGHT", statsPanel, "BOTTOMRIGHT", 0, -BANNER_GAP)
    riskBanner:SetHeight(BANNER_HEIGHT)
    local bannerBg = riskBanner:CreateTexture(nil, "BACKGROUND")
    bannerBg:SetAllPoints()
    bannerBg:SetColorTexture(1, 0.5, 0.12, 0.14)
    local bannerEdge = riskBanner:CreateTexture(nil, "BORDER")
    bannerEdge:SetPoint("TOPLEFT", riskBanner, "TOPLEFT", 0, 0)
    bannerEdge:SetPoint("BOTTOMLEFT", riskBanner, "BOTTOMLEFT", 0, 0)
    bannerEdge:SetWidth(2)
    bannerEdge:SetColorTexture(1, 0.5, 0.12, 0.9)
    riskBanner.label = riskBanner:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    riskBanner.label:SetPoint("LEFT", riskBanner, "LEFT", 8, 0)
    riskBanner.label:SetPoint("RIGHT", riskBanner, "RIGHT", -6, 0)
    riskBanner.label:SetJustifyH("LEFT")
    riskBanner.label:SetWordWrap(false)
    riskBanner:EnableMouse(true)
    Style.Tooltip(riskBanner, "Main risk", function()
        local plan = shownPlan()
        local text = plan and plan.mainRisk or ""
        return plan and plan.riskDetail and (text .. ". " .. plan.riskDetail) or text
    end)
    riskBanner:Hide()
    f.riskBanner = riskBanner

    -- Rows that stay put above the scrolling list (the Leveling tab's professions), then the list.
    local fixed = CreateFrame("Frame", nil, f)
    fixed:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -ROWS_TOP)
    fixed:SetSize(WIDTH - 52, 1)
    f.fixed, f.fixedRows = fixed, {}
    -- The steps' column labels (STEP spans the action and the item), a rule under them.
    local columns = CreateFrame("Frame", nil, f)
    columns:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -ROWS_TOP)
    columns:SetSize(WIDTH - 52, COLUMNS_HEIGHT - 2)
    for key, text in pairs(COLUMN_LABELS) do
        cell(columns, key):SetText(gray(text))
    end
    local columnsRule = columns:CreateTexture(nil, "BORDER")
    columnsRule:SetHeight(1)
    columnsRule:SetPoint("BOTTOMLEFT", columns, "BOTTOMLEFT", 0, 0)
    columnsRule:SetPoint("BOTTOMRIGHT", columns, "BOTTOMRIGHT", 0, 0)
    columnsRule:SetColorTexture(1, 1, 1, 0.15)
    f.columns = columns
    local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -(ROWS_TOP + COLUMNS_HEIGHT))
    scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -32, FOOTER_TOP)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(WIDTH - 52, 1)
    scroll:SetScrollChild(content)
    f.scroll, f.content = scroll, content
    f.rows = {}
    local empty = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    empty:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -4)
    f.empty = empty

    -- Blizzard's spinner (SharedXML SpinnerTemplate: a ring that turns by itself) over the rows
    -- while plans build. A client without the template gets the text alone.
    local okSpin, spinner = pcall(CreateFrame, "Frame", nil, f, "SpinnerTemplate")
    if not okSpin then
        spinner = CreateFrame("Frame", nil, f)
    end
    spinner:SetSize(56, 56)
    spinner:SetPoint("CENTER", scroll, "CENTER", 0, 20)
    spinner:SetFrameLevel((scroll:GetFrameLevel() or 0) + 10)
    local spinText = spinner:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    spinText:SetPoint("TOP", spinner, "BOTTOM", 0, -6)
    spinText:SetText(Style.PLANNING)
    -- What plans are built from, under it (the first build only: a replan shows the last plans dimmed).
    local spinNote = spinner:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    spinNote:SetPoint("TOP", spinText, "BOTTOM", 0, -4)
    spinNote:SetText(Style.Gray("From your gold, what you hold and the latest AH data"))
    spinner.note = spinNote
    spinner:Hide()
    f.spinner = spinner

    local refresh = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    refresh:SetSize(90, 22) -- placed right of Reload data, below
    refresh:SetText("Replan")
    f.refresh = refresh
    Style.Tooltip(refresh, "Replan", function()
        local following = ns.StepPanel.Following()
        if isFollowed(following, shownPlan()) then
            return "Rebuild the plans from your gold and data now, and switch the steps you follow to the new"
                .. " version of this plan. Sales of items you already bought are kept."
        end
        return "Rebuild the plans from your gold and data now. The plan you follow (if any) stays as it is."
    end)
    refresh:SetScript("OnClick", function()
        applyInput() -- a value typed without Enter counts too
        frame.input:ClearFocus()
        -- Replan on the plan you follow updates its steps too.
        local following = ns.StepPanel.Following()
        if isFollowed(following, shownPlan()) then
            ns.StepPanel.ReplanNow()
        else
            PlanWindow.Refresh(true)
        end
    end)

    -- The plan's main action, alone in the bottom right corner.
    local follow = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    follow:SetSize(100, 22)
    follow:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
    follow:SetText("Follow")
    Style.Tooltip(follow, function()
        return frame.follow:GetText()
    end, function()
        local following = ns.StepPanel.Following()
        if isFollowed(following, shownPlan()) then
            return "Stop following this plan. The step panel stays open."
        elseif following then
            return "Follow this plan step by step in the step panel, instead of " .. following.title .. "."
        end
        return "Follow this plan step by step in the step panel."
    end)
    follow:SetScript("OnClick", function()
        local following = ns.StepPanel.Following()
        local plan = shownPlan()
        if isFollowed(following, plan) then
            ns.StepPanel.Stop()
        elseif plan and #plan.steps > 0 then
            ns.StepPanel.Start(plan) -- replaces a plan followed on another tab
        end
    end)
    f.follow = follow

    -- Load the latest data the sync downloaded (it can't be fetched from inside the game).
    local reload = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    reload:SetSize(100, 22)
    -- Bottom left under the data's age, then Replan beside it (12 Dec 2026, the user: Replan and
    -- Reload data side by side, as in the step menu; 15 Dec 2026, moved left so the footer reads
    -- data on the left, Follow on the right). On the Settings tab Replan is hidden.
    reload:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
    refresh:SetPoint("LEFT", reload, "RIGHT", 6, 0)
    reload:SetText("Reload data")
    reload:SetScript("OnClick", function()
        PlanWindow.ReloadData()
    end)
    reload:SetScript("OnEnter", function(self)
        Compat.ShowTooltip(self, nil, { "Reload data", "Reloads the UI (like /reload) to load the newest data file."
            .. " The sync on your computer downloads one every 15 minutes (not while it sleeps: open Sync AH Data"
            .. " on your computer to get one now); addons can't fetch it themselves."
            .. " Your plan progress and settings are kept." })
    end)
    reload:SetScript("OnLeave", Compat.HideTooltip)

    f.planParts = { input, inputLabel, unit, risk, statsPanel, riskBanner, fixed, columns, scroll, refresh, follow }
    f.settings = PlanWindow.CreateSettings(f)

    local footer = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    -- One line across the window, on its own row above the buttons (beside them it was cut
    -- off once scan times joined it, 3 Dec 2026).
    footer:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 16, 40)
    footer:SetPoint("RIGHT", f, "RIGHT", -16, 0)
    footer:SetJustifyH("LEFT")
    footer:SetWordWrap(false)
    f.footer = footer
    -- A rule between the lists and the footer.
    local footerRule = f:CreateTexture(nil, "ARTWORK")
    footerRule:SetHeight(1)
    footerRule:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, FOOTER_TOP - 4)
    footerRule:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, FOOTER_TOP - 4)
    footerRule:SetColorTexture(1, 1, 1, 0.15)

    f:SetScript("OnShow", function(self)
        self:RegisterEvent("GET_ITEM_INFO_RECEIVED")
    end)
    f:SetScript("OnHide", function(self)
        self:UnregisterEvent("GET_ITEM_INFO_RECEIVED")
    end)
    f:SetScript("OnEvent", renderSoon)
    Style.PlainBackground(f)
    Style.MetalBorder(f)
    Style.SetBackgroundOpacity(f, ns.GetOpacity("planopacity"))
    f:Hide()
    return f
end

--- The Settings tab's plan window opacity, applied once the window exists.
function PlanWindow.ApplyOpacity()
    if frame then
        Style.SetBackgroundOpacity(frame, ns.GetOpacity("planopacity"))
    end
end

--- Rebuild the plans (reusing the last ones while gold, data and settings are unchanged, unless
--- `force`), then redraw.
--- Rebuild the plans (`force`: even when nothing they depend on changed) and redraw. They build a
--- slice per frame, so the game doesn't freeze; the spinner shows until they're in.
function PlanWindow.Refresh(force)
    nameRetries = 0
    local t0 = Compat.Clock()
    ns.BuildPlansSliced(force, function(r, slices)
        result, enteredTarget = r, nil
        local t1 = Compat.Clock()
        render()
        if ns.debug then -- where a Replan's time goes (6 Dec 2026: it held the game about 0.5 s)
            Compat.Print(string.format("|cff9d9d9ddebug:|r plans %s in %d ms over %d frame%s, window drawn in %d ms",
                force and "rebuilt" or "built or reused", t1 - t0, slices, slices == 1 and "" or "s", Compat.Clock() - t1))
        end
    end)
    if ns.PlansBuilding() then
        render() -- the spinner, until the callback above
    end
end

--- Redraw without replanning (e.g. after you start or stop following a plan).
function PlanWindow.Render()
    if result then
        render()
    end
end

--- Reload the UI to load the newest data file; this window opens again on the same tab after.
function PlanWindow.ReloadData()
    ForeverAHPlannerDB.ui = ForeverAHPlannerDB.ui or {}
    ForeverAHPlannerDB.ui.reopenPlans = PlanWindow.IsShown() and (selected or "most") or nil
    Compat.ReloadUI()
end

local reopenKind -- the tab to reopen once the reload's loading screen is gone

--- At login: if Reload data closed the window, reopen it, but not yet. Opened during login,
--- it was closed again in game (3 Dec 2026), most likely as the loading screen finished: the
--- game closes the windows Escape closes, and this is one (the step panel isn't, and stays).
--- So wait for LOADING_SCREEN_DISABLED (Core.lua), with a timer in case it never comes.
function PlanWindow.OnLogin()
    local ui = ForeverAHPlannerDB.ui
    if ui and ui.reopenPlans then
        reopenKind = ui.reopenPlans
        ui.reopenPlans = nil
        Compat.After(5, PlanWindow.Reopen)
    end
end

--- The loading screen is gone: reopen the window Reload data closed (once).
function PlanWindow.Reopen()
    if reopenKind then
        local kind = reopenKind
        reopenKind = nil
        PlanWindow.Toggle(kind)
    end
end

function PlanWindow.IsShown()
    return frame ~= nil and frame:IsShown()
end

--- Open (or close, if open) the window. With `kind`, open on that plan's tab, or switch to it
--- when the window is open on another. Returns false and the error when the frame can't be
--- built, e.g. a template missing on this client; the caller then prints plans to chat.
--- Open the window on `kind`'s tab (open already: switch to it).
function PlanWindow.Open(kind)
    if frame and frame:IsShown() then
        selected = TAB_LABELS[kind] and kind or selected
        PlanWindow.Refresh()
        return true
    end
    return PlanWindow.Toggle(kind)
end

function PlanWindow.Toggle(kind)
    if not frame then
        local ok, made = pcall(create)
        if not ok then
            return false, made
        end
        frame = made
    end
    if frame:IsShown() and (kind == nil or kind == selected) then
        frame:Hide()
        return true
    end
    if kind and not TAB_LABELS[kind] then
        kind = nil -- a plan without a tab (leveling, from /fahp level): open on the last tab
    end
    selected = kind or selected or "most"
    if frame:IsShown() then
        render()
        return true
    end
    frame:Show()
    PlanWindow.Refresh()
    return true
end

return PlanWindow
