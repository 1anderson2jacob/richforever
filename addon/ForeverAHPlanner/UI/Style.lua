-- Shared look for plan steps: one color per action (Buy, Post, Sell, Go), and one way of
-- writing a step, used by the plan window, the step panel and chat.

local _, ns = ...
local Compat, DataFile = ns.Compat, ns.DataFile

local Style = {}
ns.Style = Style

Style.ACTION_COLORS = {
    buy = "ff5bc0ff", -- sky blue
    vendorbuy = "ff5bc0ff", -- buying from a vendor: the same blue
    post = "ffffa94d", -- orange
    vendor = "ffd98cff", -- violet
    travel = "ff7cfc9a", -- mint green
    craft = "ff40e0d0", -- turquoise
    collect = "ffe6cc80", -- tan
    learn = "ffffd100", -- gold: an investment
    train = "ffffd100",
    level = "ff40e0d0", -- turquoise, like Craft
    rank = "ffffd100", -- gold: an investment, like Learn and Train
}
Style.ACTION_WORDS = { buy = "Buy", vendorbuy = "Buy", post = "Post", vendor = "Sell", travel = "Go", craft = "Craft",
    collect = "Get", learn = "Learn", train = "Train", level = "Level" } -- "Collect" didn't fit the plan window's action column

local PLACES = { bank = "your bank", mail = "your mailbox", warband = "the warband bank" }

-- The word both windows show by their spinner while plans build (one word for both, the user).
Style.PLANNING = "Planning..."

--- "your bank" / "your mailbox", for a Collect step.
function Style.CollectPlace(where)
    return PLACES[where] or where
end

--- Hours as "47 h", or days and hours from two days on ("2d 3h").
function Style.Hours(seconds)
    local h = math.floor(seconds / 3600 + 0.5)
    if h < 48 then
        return h .. " h"
    end
    return string.format("%dd %dh", math.floor(h / 24), h % 24)
end

-- Coin amounts ("1g 24s 4c") in their coin's color: gold, silver, copper. Gray subtext keeps
-- plain amounts (a color code inside it would end the gray early).
Style.COIN_COLORS = { g = "ffffd700", s = "ffc7c7cf", c = "ffeda55f" }

local plainMoney = DataFile.FormatMoney

-- Coin icons in place of the letters (Blizzard's own money icons, sized to the text).
-- |Tpath:height:width:x:y|t; height 0 = the text's height. y -2 sits the coin on the text's
-- baseline: at 0 it drew too high in game (3 Dec 2026).
Style.COIN_ICONS = {
    g = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:-2|t",
    s = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:-2|t",
    c = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:-2|t",
}

--- Coin icons (the default) or letters; /fahp coins switches (ForeverAHPlannerDB.ui.coinLetters).
function Style.CoinIcons()
    local db = ForeverAHPlannerDB
    return not (db and db.ui and db.ui.coinLetters)
end

-- The coin icons' textures, for an icon at another height (Style.Coins' `y`).
Style.COIN_TEXTURES = { g = "Interface\\MoneyFrame\\UI-GoldIcon", s = "Interface\\MoneyFrame\\UI-SilverIcon",
    c = "Interface\\MoneyFrame\\UI-CopperIcon" }

--- Color each coin amount of a formatted amount ("1g", "24s", "4c"), with its coin's icon in
--- place of the letter unless letters are chosen. `y`: the icon's offset from the baseline
--- (default -2, Style.COIN_ICONS: right for the larger fonts; the plan window's small row text
--- wants 0, the user, 18 Dec 2026: the coins sat below the digits there).
function Style.Coins(text, y)
    local icons = Style.CoinIcons()
    return (string.gsub(text, "(%d+)([gsc])", function(digits, unit)
        if icons then
            local icon = y and string.format("|T%s:0:0:2:%d|t", Style.COIN_TEXTURES[unit], y) or Style.COIN_ICONS[unit]
            return "|c" .. Style.COIN_COLORS[unit] .. digits .. "|r" .. icon
        end
        return "|c" .. Style.COIN_COLORS[unit] .. digits .. unit .. "|r"
    end))
end

--- Copper as "1g 24s 4c", each coin amount in its color (`y`: Style.Coins').
function Style.Money(copper, y)
    return Style.Coins(DataFile.FormatMoney(copper), y)
end

--- Copper as "1g 24s" (two largest units), each coin amount in its color.
function Style.MoneyShort(copper, y)
    return Style.Coins(DataFile.FormatMoneyShort(copper), y)
end

local money = Style.Money

function Style.Gray(text)
    return "|cff9d9d9d" .. text .. "|r"
end

function Style.Yellow(text)
    return "|cffffcc00" .. text .. "|r"
end

--- The action's word (or `word`) in the action's color.
function Style.Action(kind, word)
    return "|c" .. (Style.ACTION_COLORS[kind] or "ffffffff") .. (word or Style.ACTION_WORDS[kind] or kind) .. "|r"
end

-- Risk levels: the plan's (none / low / medium / high) and per item, plus "learning" (gray)
-- while there are under 3 days of history (Plans.ActionRisk).
Style.RISK_COLORS = { none = "ff9d9d9d", low = "ff20ff20", medium = "ffffcc00", high = "ffff5555",
    learning = "ff9d9d9d" }

--- A risk level as a colored word ("medium").
function Style.RiskTag(level)
    return "|c" .. (Style.RISK_COLORS[level] or "ffffffff") .. level .. "|r"
end

--- "medium, 1g 20s", the level in its color.
local function riskAmount(risk)
    return Style.RiskTag(risk.level)
        .. Style.Gray(risk.amount and risk.amount > 0 and (", " .. DataFile.FormatMoneyShort(risk.amount)) or "")
end

--- A step's risk in one line: "Risk: medium, 1g 20s: few sales seen, slow to sell (about 3
--- days)." `risk` is the step's { level, amount, why } (Plans.ActionRisk); nil gives nil.
--- Style.RiskRow is its short form: a label, "medium, 1g 20s", and tooltip lines with the reasons.
function Style.RiskLine(risk, step)
    if not risk then
        return nil
    end
    -- A recipe (trained or bought) or a reagent carries the risk of the crafting it's for, not of
    -- its own few silver (the user, 9 Dec 2026: "Risk: high, 10g 77s" on a 4s Train step).
    local label = "Risk: "
    if step and (step.type == "train" or (step.type == "buy" and step.teaches)) then
        label = "Risk of the crafting it pays for: "
    elseif step and (step.reagent or step.type == "vendorbuy") then
        label = "Risk of the craft it's for: "
    end
    return label .. riskAmount(risk) .. Style.Gray(": " .. table.concat(risk.why, ", ") .. ".")
end

function Style.RiskRow(risk, step)
    local crafting = step and (step.type == "train" or step.type == "vendorbuy" or step.reagent
        or (step.type == "buy" and step.teaches))
    local label = crafting and "Crafting risk" or "Risk"
    local lines = { label .. ": " .. riskAmount(risk) }
    for _, why in ipairs(risk.why) do
        lines[#lines + 1] = Style.Gray("- " .. why)
    end
    return label, riskAmount(risk), lines
end

--- "Alliance AH" / "Blackwater AH".
function Style.PlaceName(where)
    if where == "neutral" then
        return "Blackwater AH"
    end
    return (Compat.PlayerFaction() or "your faction's") .. " AH"
end

--- The item's link when `link` is set and the client has it, else its name, else "item <id>"
--- (and a request to load it; GET_ITEM_INFO_RECEIVED follows).
function Style.ItemText(itemId, link)
    if link then
        local l = Compat.ItemLink(itemId)
        if l then
            return l
        end
    end
    local name = Compat.ItemName(itemId)
    if not name then
        Compat.RequestItem(itemId)
        return "item " .. itemId
    end
    return name
end

--- Give `widget` a hover description: a title and a line of text. `text` may be a function,
--- called on hover, for buttons whose meaning changes (Follow / Stop, Replan).
function Style.Tooltip(widget, title, text)
    widget:SetScript("OnEnter", function(self)
        local body = type(text) == "function" and text() or text
        ns.Compat.ShowTooltip(self, nil, { type(title) == "function" and title() or title, body })
    end)
    widget:SetScript("OnLeave", ns.Compat.HideTooltip)
end

--- A small text button for a window's title bar (the Plans / Steps links between the windows):
--- top-left corner, small font, a tooltip.
function Style.TitleButton(parent, label, tip, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(54, 18)
    b:SetPoint("TOPLEFT", parent, "TOPLEFT", 6, -3)
    b:SetText(label)
    b:SetNormalFontObject("GameFontNormalSmall")
    b:SetHighlightFontObject("GameFontHighlightSmall")
    b:SetScript("OnClick", onClick)
    Style.Tooltip(b, label, tip)
    return b
end

-- A BasicFrameTemplateWithInset window's background textures (Blizzard_UIPanelTemplates'
-- UIPanelTemplates.xml, Forever's UI source): the rock behind it all, the title bar's, its
-- streaks and the marble inset. The borders, text and buttons are left solid.
local BACKGROUNDS = { "Bg", "TitleBg", "TopTileStreaks", "InsetBg" }

--- Replace a BasicFrameTemplateWithInset window's textured backgrounds (the rock behind it all
--- and the marble inset) with a flat dark fill, so text over them reads evenly. Both go: below
--- full opacity the rock shows through the inset. The opacity setting still fades them
--- (SetAlpha, not the color's alpha).
function Style.PlainBackground(f)
    for _, key in ipairs({ "Bg", "InsetBg" }) do
        local tex = f[key]
        if type(tex) == "table" and tex.SetColorTexture then
            tex:SetColorTexture(0.07, 0.07, 0.08, 1)
        end
    end
end

-- A BasicFrameTemplate window's border pieces (UIPanelTemplates.xml): the old "UI-Frame" art.
local OLD_BORDER = { "TopLeftCorner", "TopRightCorner", "TopBorder", "BotLeftCorner", "BotRightCorner",
    "BottomBorder", "LeftBorder", "RightBorder" }

--- Give a BasicFrameTemplateWithInset window the bags' metal border in place of the template's
--- old one. Its close button is the 24x24 red one (UIPanelCloseButtonDefaultAnchors), drawn for
--- the metal frame's top-right corner (the bags', PortraitFrameFlatTemplate); in the old border's
--- thin title bar it looked too big. The metal border is a NineSlice panel with the portrait-less
--- layout (ButtonFrameTemplateNoPortrait, as DefaultPanelTemplate uses; NineSliceLayouts.lua in
--- Forever's UI source): its top edge rises above the window and holds the button, as on the
--- bags. It sits at the window's own frame level, under the title buttons and content.
function Style.MetalBorder(f)
    for _, key in ipairs(OLD_BORDER) do
        local tex = f[key]
        if type(tex) == "table" and tex.Hide then
            tex:Hide()
        end
    end
    -- The metal left edge is 4 px further in than the old one (DefaultPanelTemplate's Bg starts at
    -- x 6, the template's at 2): move the backgrounds' left sides in, or they show outside it.
    for key, left in pairs({ Bg = { 6, -21 }, TitleBg = { 6, -1 }, TopTileStreaks = { 4, -21 }, InsetBg = { 8, -24 } }) do
        local tex = f[key]
        if type(tex) == "table" and tex.SetPoint then
            tex:SetPoint("TOPLEFT", f, "TOPLEFT", left[1], left[2])
        end
    end
    f.layoutType = "ButtonFrameTemplateNoPortrait" -- read by the NineSlice panel's OnLoad
    f.NineSlice = CreateFrame("Frame", nil, f, "NineSlicePanelTemplate")
    f.NineSlice:SetFrameLevel(f:GetFrameLevel())
end

--- Fade a window's background to `percent` opacity (the Settings tab's opacity sliders).
function Style.SetBackgroundOpacity(f, percent)
    for _, key in ipairs(BACKGROUNDS) do
        local tex = f[key]
        if type(tex) == "table" and tex.SetAlpha then
            tex:SetAlpha(percent / 100)
        end
    end
end

--- A trip step's text: "Go to the Alliance AH in Ironforge", "Go back to the Alliance AH" (the
--- plan was there before), "Go to the Blackwater AH in Gadgetzan", or "Go to a Blackwater AH"
--- when the plan doesn't know which. Trips saved before location-aware planning have no
--- `minutes`: then a trip to your faction's AH that isn't the first is a way back.
function Style.TravelText(step)
    if step.detour then
        -- Part B: a trip to a vendor, trainer or bank away from the AH.
        local who = step.npc or (step.where == "bank" and "the bank")
            or (step.where == "trainer" and step.skillLine and ("your " .. Style.ProfessionName(step.skillLine) .. " trainer"))
            or ("a " .. step.where)
        return Style.Action("travel") .. " to " .. who .. (step.place and (" in " .. step.place) or "")
    end
    local back = step.back or (step.where ~= "neutral" and not step.start and step.minutes == nil)
    if step.where == "neutral" and not step.place then
        return Style.Action("travel") .. " to a Blackwater AH"
    end
    return Style.Action("travel") .. (back and " back to the " or " to the ") .. Style.PlaceName(step.where)
        .. (step.place and (" in " .. step.place) or "")
end

--- "Gerrig, Ironforge": who and where a step is done (location-aware planning, Part B), or nil.
function Style.NpcPlace(step)
    if step.npc and step.place then
        return step.npc .. ", " .. step.place
    end
    return step.npc or step.place
end

--- How long a trip step takes, for gray text: "about 6 min" (Shortest Path Forever's estimate
--- when the plan was made), or for a Blackwater trip it couldn't time, the settings tab's round
--- trip (`roundTrip`, minutes). Nil when there's nothing to say.
function Style.TravelTime(step, roundTrip)
    if step.detour and step.unknown and step.npc and step.minutes then
        return string.format("about %d min to the zone; their spot isn't recorded yet",
            math.max(1, math.floor(step.minutes + 0.5)))
    elseif step.detour and step.unknown and step.npc then
        return "travel time not known: once you've talked to them, plans know where"
    elseif step.detour and not step.place then
        return "not recorded yet: talk to the trainer once and plans will know where"
    elseif step.estimated and step.minutes then
        return step.minutes < 1 and "under a minute away" or string.format("about %d min", math.floor(step.minutes + 0.5))
    elseif step.where == "neutral" then
        local trip = roundTrip and string.format("round trip planned at %d min, /fahp set travel", roundTrip)
        if step.place then
            return trip
        end
        return "Booty Bay, Gadgetzan or Everlook" .. (trip and ("; " .. trip) or "")
    end
    return nil
end

--- How to learn a Learn step's recipe, from where its recipe item is: only AH purchases come by
--- mail (11 Dec 2026, the user: a recipe bought from Kendor Kabonka said to take it from the
--- mailbox). Steps saved before `bought` were AH ones.
function Style.LearnHow(step)
    if step.held and step.held ~= "bags" then
        return string.format("You have it (%s): take it out, then right-click it in your bags.",
            Style.CollectPlace(step.held))
    elseif step.held then
        return "You have it: right-click it in your bags."
    elseif step.bought == "vendor" then
        return "Right-click the recipe in your bags."
    end
    return "Take the recipe from your mailbox, then right-click it in your bags."
end

--- A recipe's name: its spell's ("Transmute: Arcanite"), else the item that teaches it.
function Style.RecipeName(spellId, itemId)
    return (spellId and Compat.SpellName(spellId)) or (itemId and Style.ItemText(itemId)) or ("recipe " .. tostring(spellId))
end

--- A profession's name from its skill line: your skill list's, else a trainer's recorded one.
function Style.ProfessionName(skillLine)
    local state = ns.CharState and ns.CharState()
    for _, p in ipairs(state and state.professions and state.professions.list or {}) do
        if tonumber(p.skillLine) == skillLine then
            return p.name
        end
    end
    local t = ForeverAHPlannerDB and ForeverAHPlannerDB.trainers and ForeverAHPlannerDB.trainers[skillLine]
    return t and t.name or "profession"
end

--- A recipe step's figures as two-column tooltip rows ({ label, value }; Compat.ShowTooltip):
--- the recipe and its skill, what crafting with it nets a day after risk (left out when nothing:
--- a recipe learned to level said "0c a day"), and its payback. `y`: Style.Coins'.
function Style.PaybackRows(step, y)
    local rows = {
        { "Teaches", string.format("%s (%d)", Style.RecipeName(step.teaches or step.spellId, step.itemId), step.level or 0) },
    }
    if (step.perDay or 0) > 0 then
        rows[#rows + 1] = { "Nets after risk", Style.MoneyShort(step.perDay, y) .. " a day" }
    end
    if step.payback then
        rows[#rows + 1] = { "Pays for itself", step.payback < 1 and "in under a day"
            or string.format("in %d days", math.ceil(step.payback)) }
    end
    return rows
end

-- A Rank step's action word, by how the rank is gained.
local RANK_WORDS = { trainer = "Train", book = "Read", quest = "Quest" }

--- A Rank step's action word ("Train", "Read", "Quest") in the action's color.
function Style.RankAction(step)
    return Style.Action("rank", RANK_WORDS[step.how] or "Rank")
end

--- "Artisan Cooking": the rank a Rank step gains.
function Style.RankName(step)
    return (ns.Ranks.NAMES[step.tier] or "Next rank") .. " " .. Style.ProfessionName(step.skillLine)
end

--- Where a Rank step is done, for your faction (nil: any trainer of the profession), and its
--- rule (Ranks.RULES: quest, note, item).
function Style.RankWhere(step)
    local rule = ns.Ranks.RULES[step.skillLine] and ns.Ranks.RULES[step.skillLine][step.tier]
    return ns.Ranks.Where(rule, Compat.PlayerFaction()), rule or {}
end

--- A Rank step's cost: its coins, or "cost not seen yet" (a trainer not visited).
function Style.RankCost(step)
    if step.costKnown == false then
        return "cost not seen yet"
    end
    return money(step.price or 0)
end

--- One Rank step as text (opts.links: item links).
local function rankText(step, opts)
    local where, rule = Style.RankWhere(step)
    local name = Style.RankName(step)
    if step.how == "trainer" then
        return string.format("%s %s at %s  %s", Style.RankAction(step), name,
            where or ("your " .. Style.ProfessionName(step.skillLine) .. " trainer"),
            Style.Gray(string.format("(%s; up to %d)", Style.RankCost(step), step.to)))
    elseif step.how == "book" then
        local book = Style.ItemText(step.itemId, opts.links)
        if step.where == "bags" then
            return string.format("%s %s for %s  %s", Style.RankAction(step), book, name,
                Style.Gray("(right-click it in your bags; up to " .. step.to .. ")"))
        end
        return string.format("%s %s for %s  %s", Style.RankAction(step), book, name,
            Style.Gray(string.format("(buy it from %s for %s; up to %d)", where or "its vendor",
                plainMoney(step.price or 0), step.to)))
    end
    return string.format("%s %s for %s  %s", Style.RankAction(step), rule.quest or "the rank's quest", name,
        Style.Gray(string.format("(%s; level %d; up to %d)", where or "?", step.level or 0, step.to)))
end

--- A trip as a short title, where first: "Go to Wetlands (Wenna Silkbeard)", so that a row too
--- narrow for it cuts who, not where.
local function tripTitle(step)
    if not step.place then
        return Style.TravelText(step)
    end
    local who = not step.detour and Style.PlaceName(step.where) or step.npc or step.where
    return string.format("%s %sto %s (%s)", Style.Action("travel"), step.back and "back " or "", step.place, who)
end

--- A step as a short title, its action word colored: "Buy 28 x Mageweave Cloth", for the step
--- panel's collapsed rows.
function Style.StepTitle(step)
    local action = Style.Action(step.type)
    if step.type == "travel" then
        return tripTitle(step)
    elseif step.type == "rank" then
        return Style.RankAction(step) .. " " .. Style.RankName(step)
    elseif step.type == "level" then
        return string.format("%s %s to %d", action, Style.ProfessionName(step.skillLine), step.to)
    elseif step.type == "learn" or step.type == "train" then
        return action .. " " .. Style.RecipeName(step.spellId, step.type == "learn" and step.itemId or nil)
    elseif step.type == "collect" then
        return string.format("%s %d item%s from %s", action, step.qty, step.qty == 1 and "" or "s",
            Style.CollectPlace(step.where))
    end
    -- One of something needs no count, and long recipe names need the room.
    return action .. (step.qty == 1 and " " or string.format(" %d x ", step.qty)) .. Style.ItemText(step.itemId)
end

--- A step's price each and what it comes to, in copper (nil: none). Buys at the plan's expected
--- price (their max is in the step panel and the tooltip), posts at their price before the AH's
--- cut; a one-off cost (training, a rank) is a total only.
function Style.StepPrice(step)
    local each
    if step.type == "buy" then
        each = step.avgBuy or step.price
    elseif step.type == "vendorbuy" or step.type == "vendor" or step.type == "post" then
        each = step.price
    elseif step.type == "train" or step.type == "rank" then
        return nil, step.price
    end
    return each, each and each * (step.qty or 1)
end

--- "in 3 h", yellow, for a craft waiting for its cooldown; nil when it isn't.
function Style.WaitText(step)
    local wait = step.status ~= "done" and step.readyAt and step.readyAt - Compat.Now()
    if wait and wait > 0 then
        return Style.Yellow("in " .. (wait < 3600 and (math.ceil(wait / 60) .. " m") or Style.Hours(wait)))
    end
    return nil
end

--- The casts a Level step is expected to take.
function Style.LevelCasts(step)
    local casts = 0
    for _, sg in ipairs(step.segments or {}) do
        casts = casts + sg.casts
    end
    return casts
end

--- How long the casts left in a Craft or Level step take, as "25 s", "12 min" or "1 h 5 min"
--- (23 Dec 2026, the user: so you know when you can walk away); nil when the game doesn't say.
function Style.CastTime(step)
    local seconds = 0
    if step.type == "craft" then
        local each = Compat.CastSeconds(step.spellId)
        seconds = each and each * math.max(0, step.qty - (step.done or 0)) or 0
    elseif step.type == "level" then
        local rank = step.from + (step.done or 0)
        for _, sg in ipairs(step.segments or {}) do
            local each = Compat.CastSeconds(sg.spellId)
            if not each or each <= 0 then
                return nil -- a part unknown: no total rather than one too low
            end
            -- The stretch you're in: the share of its points still to gain.
            local share = math.max(0, math.min(1, (sg.to - rank) / math.max(1, sg.to - sg.from)))
            seconds = seconds + each * sg.casts * share
        end
    end
    if seconds <= 0 then
        return nil
    elseif seconds < 90 then
        return math.ceil(seconds) .. " s"
    end
    local minutes = math.ceil(seconds / 60)
    if minutes < 60 then
        return minutes .. " min"
    end
    return string.format("%d h %d min", math.floor(minutes / 60), minutes % 60)
end

--- The one value on a collapsed row (the user, 21 Dec 2026: one per row, to keep long names
--- whole): what a step costs or brings in, a trip's time, a craft's cooldown wait or
--- casting time, a Level step's casting time; "" when there's nothing to say. `y`: Style.Coins'.
function Style.StepValue(step, y)
    if step.type == "travel" then
        if not (step.estimated and step.minutes) then
            return ""
        end
        return Style.Gray(step.minutes < 1 and "< 1 min" or string.format("%d min", math.floor(step.minutes + 0.5)))
    elseif step.type == "craft" then
        local time = Style.CastTime(step)
        return Style.WaitText(step) or (time and Style.Gray(time)) or ""
    elseif step.type == "level" then
        return Style.Gray(Style.CastTime(step) or (Style.LevelCasts(step) .. " casts"))
    elseif step.type == "rank" and step.costKnown == false then
        return Style.Gray("not seen")
    end
    local _, total = Style.StepPrice(step)
    return total and Style.MoneyShort(total, y) or ""
end

--- One step as text, its action word colored. opts.links: item links instead of names (chat
--- and the step panel); opts.travelMinutes: the planned round trip, shown on the trip step.
function Style.StepText(step, opts)
    opts = opts or {}
    local item = step.itemId and Style.ItemText(step.itemId, opts.links)
    if step.type == "level" then
        local casts = Style.LevelCasts(step)
        local first = step.segments and step.segments[1]
        return string.format("%s %s from %d to %d  %s", Style.Action("level"), Style.ProfessionName(step.skillLine),
            step.from, step.to, Style.Gray(string.format("(about %d casts%s)", casts,
                first and (", starting with " .. Style.RecipeName(first.spellId, first.itemId)) or "")))
    elseif step.type == "rank" then
        return rankText(step, opts)
    elseif step.type == "train" then
        local at = Style.NpcPlace(step)
        return string.format("%s %s at your %s trainer for %s%s", Style.Action("train"), Style.RecipeName(step.spellId),
            Style.ProfessionName(step.skillLine), money(step.price or 0), at and ("  " .. Style.Gray("(" .. at .. ")")) or "")
    elseif step.type == "learn" then
        return string.format("%s %s from %s  %s", Style.Action("learn"), Style.RecipeName(step.spellId, step.itemId), item,
            Style.Gray(step.held and step.held ~= "bags" and ("(you have it: " .. Style.CollectPlace(step.held) .. ")")
                or step.held and "(you have it: right-click it in your bags)" or "(right-click it in your bags)"))
    elseif step.type == "buy" then
        local about = step.avgBuy and string.format(", about %s each, %s in all", plainMoney(step.avgBuy),
            plainMoney(step.avgBuy * step.qty)) or ""
        return string.format("%s up to %d x %s at %s or less  %s", Style.Action("buy"), step.qty, item,
            money(step.price), Style.Gray("(" .. Style.PlaceName(step.where) .. about .. ")"))
    elseif step.type == "post" then
        return string.format("%s %d x %s at %s for %d h  %s", Style.Action("post"), step.qty, item, money(step.price),
            step.hours or 24, Style.Gray("(" .. Style.PlaceName(step.where) .. ", not below "
                .. plainMoney(step.minPrice or 0) .. ")"))
    elseif step.type == "vendor" then
        return string.format("%s %d x %s to a vendor for %s each  %s", Style.Action("vendor"), step.qty, item,
            money(step.price), Style.Gray("(" .. plainMoney(step.price * step.qty) .. " in all)"))
    elseif step.type == "vendorbuy" then
        local total = plainMoney(step.price * step.qty) .. " in all"
        if step.npc or step.place then
            return string.format("%s %d x %s from %s for %s each  %s", Style.Action("vendorbuy"), step.qty, item,
                step.npc or "a vendor", money(step.price),
                Style.Gray("(" .. (step.place and (step.place .. ", ") or "") .. total .. ")"))
        end
        return string.format("%s %d x %s from a vendor for %s each  %s", Style.Action("vendorbuy"), step.qty, item,
            money(step.price), Style.Gray("(" .. total .. "; trade goods vendors, or your profession's supplier)"))
    elseif step.type == "craft" then
        local notes = {}
        if step.makes and step.makes ~= step.qty then
            notes[#notes + 1] = "makes " .. step.makes
        end
        notes[#notes + 1] = "in your profession window"
        if step.castNo then
            notes[#notes + 1] = string.format("cast %d of %d, one per %s cooldown", step.castNo, step.casts,
                Style.Hours(step.cooldown))
        elseif step.recurring then
            notes[#notes + 1] = "one cast each time it's ready, every " .. Style.Hours(step.cooldown)
        elseif step.cooldown then
            notes[#notes + 1] = Style.Hours(step.cooldown) .. " cooldown"
        end
        local wait = step.status ~= "done" and step.readyAt and step.readyAt - Compat.Now()
        if wait and wait > 0 then
            notes[#notes + 1] = (step.done and step.done > 0 and "next" or "first") .. " cast in "
                .. DataFile.FormatAge(wait)
        end
        return string.format("%s %d x %s  %s", Style.Action("craft"), step.qty, item,
            Style.Gray("(" .. table.concat(notes, ", ") .. ")"))
    elseif step.type == "collect" then
        local list = {}
        for _, it in ipairs(step.items or {}) do
            list[#list + 1] = it.qty .. " x " .. Style.ItemText(it.itemId, opts.links)
        end
        return string.format("%s from %s%s: %s", Style.Action("collect"), Style.CollectPlace(step.where),
            step.place and (" in " .. step.place) or "", table.concat(list, ", "))
    elseif step.type == "travel" then
        local time = Style.TravelTime(step, opts.travelMinutes)
        return Style.TravelText(step) .. (time and ("  " .. Style.Gray("(" .. time .. ")")) or "")
    end
    return step.type
end

return Style
