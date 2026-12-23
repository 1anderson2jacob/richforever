-- The step panel (phase 2b, "guide, don't drive"; docs/spec.md, Addon): follows one plan
-- step by step. Addon code cannot search, buy or post on Forever, so for each step the panel
-- prints the item as a chat link; you shift-click it, press the window's Search and click the
-- item; the panel reads the listings the window loaded, checks the step's stored assumption,
-- and tracks your buys (purchase signals) and posts (bag count).
-- The panel is a standing window: open from login until you close it, docked to the auction
-- window while that is open, elsewhere where you dragged it. It is an accordion (21 Dec 2026):
-- the current step open at the top, the next ones as rows under it; a click opens one in place.
-- It is meant to stay on screen, so it looks like the game's quest tracker (22 Dec 2026): no
-- window, text straight over the game, clicks between the lines going through to the world.

local _, ns = ...
local Compat = ns.Compat

local StepPanel = {}
ns.StepPanel = StepPanel

-- Measures are the quest tracker's where it has them (Blizzard_ObjectiveTracker in Forever's UI
-- source: 260 wide plus the column its icons hang in, 32 px header, 4 px between lines).
local WIDTH = 280
local HEADER_HEIGHT = 32
local TEXT_LEFT = 26 -- the text's left edge; icons and step numbers sit in the column before it
local TEXT_WIDTH = WIDTH - TEXT_LEFT
local ICON_SIZE = 20
local LINE_GAP = 4
-- Every step has a thin border (the user, 22 Dec 2026), reaching a little past the text and staying
-- inside the header's lines: BOX_SIDE px beside it, CARD_PAD over and under an open step's text,
-- ROW_PAD a row's, BOX_GAP between two borders.
local BOX_SIDE, CARD_PAD, ROW_PAD, BOX_GAP = 6, 5, 4, 3
local BUTTON_HEIGHT, BUTTON_GAP = 16, 5
local BUTTONS_WIDTH = 86 -- "Do now | Skip"
local SUB_CHARS = 19 -- a longer place doesn't fit beside the buttons: the message lines say it
local LIST_MAX = 8 -- rows of an item list shown at once; the mouse wheel moves through the rest
local BANK_TABS = 56 -- room for the bank window's page tabs
local PLACE_HEIGHT = 320 -- the height a position not saved by its top is read with (place)
local ICON_TRAVEL = "Interface\\Icons\\INV_Misc_Map_01"
local ICON_ADDON = "Interface\\Icons\\INV_Misc_Coin_02"
local ICON_COLLECT = "Interface\\Icons\\INV_Misc_Bag_08"
-- Where a step happens, under its headline, when it isn't an auction house.
local SUBS = { vendor = "Any vendor", vendorbuy = "A vendor",
    learn = "Your bags" }
StepPanel.WATCHDOG_SECONDS = 20

local Style = ns.Style
-- Coins level with the digits in the tracker's line font, as in the plan window's rows (measured on
-- the user's screenshot, 22 Dec 2026: the default sat 2 px low). In text with line spacing the game
-- draws them higher, so lines with coins get none (setText).
local COIN_Y = 0
local function money(copper)
    return Style.Money(copper, COIN_Y)
end
local frame -- the panel, built on first use
local docked = false -- anchored to the auction window
local viewing -- index of the step open besides the current one, or nil
local ahOpen, bankOpen, merchantOpen, side = false, false, false, nil
-- [step index] = { check, deposit, mixed, full }, from the last listings seen for each step since
-- the current step changed: opening another step's item leaves the current one's prices alone.
local live = {}
local note -- where an item you opened belongs, when its step can't be done here and now
-- Tracking of the current step: { index, base, doneBase, sources }. base is the bag count when
-- tracking began; sources counts units bought since then, per purchase signal. The signals are
-- kept apart and the largest counts, so one purchase reported by two of them isn't counted twice.
local track
local auctions = {} -- auctionID -> { itemId, qty } from the last item results read
local announced, pendingLink = {}, nil
local pendingShow -- step whose item to show in the AH once the client has its key info
local sent, answered, warned = 0, 0, false -- watchdog: searches sent / answered

local function debug(msg)
    if ns.debug then
        Compat.Print("|cff9d9d9ddebug:|r " .. msg)
    end
end

local function currentRun()
    local state = ns.CharState and ns.CharState()
    return state and state.run
end

--- The step to do now (nil when the plan is finished or only waits for a cooldown), and the
--- run. The run's cooldown crafts take the character's cooldowns first (Detect reads them).
local function currentStep()
    local run = currentRun()
    if not run then
        return nil, nil
    end
    local state = ns.CharState()
    ns.Run.SyncCooldowns(run, state.cooldowns)
    StepPanel.SyncSkill(run, state)
    -- A recipe you already know (learned before this was tracked) needs no Learn step.
    local known
    for _, s in ipairs(run.steps) do
        if (s.type == "learn" or s.type == "train") and s.status == "todo" then
            known = known or ns.Holdings.Known(state)
            if known[s.spellId] then
                ns.Run.Complete(run, s, true)
            end
        end
    end
    return ns.Run.Current(run, Compat.Now()), run
end

--- Your skill in profession `skillLine` from the skill list Detect keeps, and its maximum; nil
--- when the list doesn't have it.
local function skillIn(state, skillLine)
    for _, p in ipairs(state.professions and state.professions.list or {}) do
        if tonumber(p.skillLine) == skillLine then
            return tonumber(p.rank), tonumber(p.max)
        end
    end
    return nil
end

--- Level steps follow your real skill: points gained count, and the step is done at its target.
--- Rank steps are done once the profession's maximum reaches theirs. Returns the steps it finished.
function StepPanel.SyncSkill(run, state)
    local finished = {}
    for _, s in ipairs(run.steps) do
        if s.type == "level" and s.status == "todo" then
            local rank = skillIn(state, s.skillLine)
            if rank and ns.Run.Progress(run, s, rank - s.from) then
                finished[#finished + 1] = s
            end
        elseif s.type == "rank" and s.status == "todo" then
            local _, max = skillIn(state, s.skillLine)
            if max and max >= s.to then
                s.done = 1
                ns.Run.Complete(run, s)
                finished[#finished + 1] = s
            end
        end
    end
    return finished
end

--- The leveling segment for your current skill in a Level step, its chance of a point (0..1).
local function levelNow(step)
    local rank = skillIn(ns.CharState(), step.skillLine) or step.from
    local seg = step.segments and step.segments[#step.segments]
    for _, sg in ipairs(step.segments or {}) do
        if rank < sg.to then
            seg = sg
            break
        end
    end
    local r = seg and ns.Holdings.Recipe(FAHP_Data, seg.spellId)
    return seg, r and ns.Leveling.Chance(r, rank) or nil, rank
end

--- A line for each tool recipe `spellId` needs (data file minor 5) that isn't in your bags: take
--- the one you have from the bank, or you have none. Empty when all are in your bags.
local function toolLines(spellId)
    local r = spellId and ns.Holdings.Recipe(FAHP_Data, spellId)
    local lines, held = {}, nil
    for _, items in ipairs(r and r.tools or {}) do
        local inBags = false
        for _, id in ipairs(items) do
            inBags = inBags or Compat.ItemCount(id) > 0
        end
        if not inBags then
            held = held or ns.Holdings.Tools(ns.CharState(), ForeverAHPlannerDB.warband)
            local have
            for _, id in ipairs(items) do
                have = have or (held[id] and id)
            end
            local name = Style.RecipeName(spellId, r.item)
            if have then
                lines[#lines + 1] = Style.Yellow(string.format("Take your %s from your %s: %s needs it in your bags.",
                    Style.ItemText(have), ns.Holdings.PLACE_NAMES[held[have]] or held[have], name))
            else
                lines[#lines + 1] = Style.Yellow(string.format("%s needs %s in your bags.", name,
                    Style.ItemText(items[1])))
            end
        end
    end
    return lines
end

--- "Transmute: Arcanite" (the recipe's spell), else the item it makes.
local function recipeText(step)
    return Compat.SpellName(step.spellId) or Style.ItemText(step.itemId)
end

--- "in 14 h", "in 25m": time until a cooldown ends.
local function inTime(seconds)
    return "in " .. ns.DataFile.FormatAge(seconds)
end

local placeName = Style.PlaceName

--- What to do for a step, in one line (action word colored, item linked).
function StepPanel.Instruction(step)
    return Style.StepText(step, { links = true })
end

--- Saved panel state (account-wide): hidden (closed with its X) and the undocked position.
local function ui()
    ForeverAHPlannerDB.ui = ForeverAHPlannerDB.ui or {}
    return ForeverAHPlannerDB.ui
end

--- Print the step to chat with its item link, once per step per session (or again with
--- `force`). Hidden with the chat messages (ns.Notice) unless `asked`: /fahp step, or the
--- AH window not taking the item.
local function announce(step, force, asked)
    if not step or (announced[step.index] and not force) then
        return
    end
    local run = currentRun()
    local _, total = ns.Run.Counts(run)
    announced[step.index] = true
    local say = asked and function(msg) Compat.Print(msg) return true end or ns.Notice
    if not say(string.format("Step %d of %d: %s", step.index, total, StepPanel.Instruction(step))) then
        return
    end
    if step.itemId and not Compat.ItemLink(step.itemId) then
        pendingLink = step.index -- print the link when the client has loaded the item
    end
end

--- Link the step's item where a shift-click on an item would (Compat.InsertLink: chat, the box
--- you're typing in, the AH's search); a Train step's recipe spell.
local function linkStep(step)
    if step and step.itemId then
        Compat.InsertItemLink(step.itemId)
    elseif step and step.type == "train" and step.spellId then
        Compat.InsertLink(Compat.SpellLink(step.spellId))
    end
end

--- Show the step's item in the auction window (its listings, as if you'd clicked it in the
--- search results); the live check runs when they load.
local function showInAH(step)
    if not (step and step.itemId) then
        return
    end
    if not ahOpen then
        Compat.Print("Open an auction window first, then click the item's icon to see its listings.")
        return
    end
    local exact = step.key == tostring(step.itemId) -- variants (random suffixes) need a name search
    local result = Compat.ShowInAuctionHouse(step.itemId, exact, step.type == "buy" and (step.avgBuy or step.price) or nil)
    debug("show item " .. step.itemId .. ": " .. tostring(result))
    pendingShow = result == "pending" and step or nil
    if result == nil then
        Compat.Print("The auction window didn't take it. Shift-click the link and press Search instead.")
        announce(step, true, true)
    end
end

--- Show `recipe` ({ spellId, itemId }) in the profession window, or say in chat why not.
local function openRecipe(recipe)
    local ok, why = Compat.OpenRecipe(recipe.spellId)
    debug("open recipe " .. recipe.spellId .. ": " .. (ok and "asked" or why))
    if not ok then
        Compat.Print(string.format("Can't open %s: %s.", Style.RecipeName(recipe.spellId, recipe.itemId), why))
    end
end

--- Start tracking the current step. Buys count purchase events (on Forever purchases arrive
--- by mail, so bags only see them later) or units gained in bags, whichever is more; posts
--- count units lost from bags while the AH is open, vendor sales while a merchant is open.
--- Crafts count casts of the recipe (or units made, if more); buys from a vendor count units
--- gained while a merchant is open; a Collect step counts each item's units gained in bags.
local function rebase(step)
    if step and step.type == "collect" then
        local bases = {}
        for _, it in ipairs(step.items or {}) do
            bases[it.itemId] = Compat.ItemCount(it.itemId)
        end
        track = { index = step.index, bases = bases, doneBase = step.done, sources = {} }
    elseif step and step.itemId then
        track = { index = step.index, base = Compat.ItemCount(step.itemId), doneBase = step.done, sources = {} }
    else
        track = nil
    end
end

local function tracking(step)
    if step.type == "buy" or step.type == "craft" or step.type == "collect" then
        return true
    elseif step.type == "post" then
        return ahOpen
    elseif step.type == "vendor" or step.type == "vendorbuy" then
        return merchantOpen
    end
    return false
end

--- Units (casts for a craft) done since tracking began.
local function trackedDelta(step)
    if step.type == "collect" then
        local done = 0
        for _, it in ipairs(step.items or {}) do
            done = done + math.min(it.qty, math.max(0, Compat.ItemCount(it.itemId) - (track.bases[it.itemId] or 0)))
        end
        return done
    end
    local count = Compat.ItemCount(step.itemId)
    local delta
    if step.type == "buy" or step.type == "vendorbuy" then
        delta = count - track.base
    elseif step.type == "craft" then
        delta = math.floor((count - track.base) / (step.perCraft or 1))
    else
        return track.base - count -- posts and vendor sales: units gone from bags
    end
    for _, n in pairs(track.sources) do
        delta = math.max(delta, n)
    end
    return delta
end

local DONE_VERB = { buy = "bought", post = "posted", vendor = "sold", vendorbuy = "bought", craft = "crafted",
    collect = "collected", learn = "learned", train = "trained" }

local render
local advanced
local reminder = { at = nil, token = 0 } -- the cooldown the reminder timer waits for

local scheduleReminder

--- The timer for a cooldown ending at `at` ran: if a followed plan's cooldown craft is ready,
--- say so in chat (it becomes the step, Run.Current puts it first); if the cooldown moved (a
--- cast of another recipe in its category), wait for the new time.
local function remind(at)
    reminder.at = nil
    local _, run = currentStep()
    if not run then
        return
    end
    local now = Compat.Now()
    for _, s in ipairs(run.steps) do
        if s.type == "craft" and s.cooldown and s.status == "todo" and s.readyAt == at
            and not ns.Run.WaitLeft(s, now) then
            Compat.Print(string.format("|cff40e0d0Ready:|r %s is off cooldown. Step %d: %s", recipeText(s), s.index,
                StepPanel.Instruction(s)))
            advanced()
            render()
            return
        end
    end
    local waiting = ns.Run.NextWait(run, now)
    if waiting and waiting.readyAt ~= at then
        scheduleReminder()
    end
end

--- Set a timer for the followed plan's next cooldown (one at a time; a newer one replaces it).
--- Timers don't survive a logout: at login the step is simply ready, and Run.Current puts it
--- first.
scheduleReminder = function()
    local run = currentRun()
    local step, left = nil, nil
    if run then
        step, left = ns.Run.NextWait(run, Compat.Now())
    end
    if not step then
        reminder.at = nil
        return
    end
    if reminder.at == step.readyAt then
        return
    end
    local at = step.readyAt
    reminder.at = at
    reminder.token = reminder.token + 1
    local mine = reminder.token
    Compat.After(left + 1, function()
        if mine == reminder.token then
            remind(at)
        end
    end)
end

-- Done and Skip on the current step do nothing for a moment after another step takes its place:
-- a double-click, or a purchase counted just as you press Done, would finish that one too.
local SETTLE_SECONDS = 0.5
local settling, settleToken = false, 0
local lastCurrent -- index of the current step when `advanced` last ran
local flashDue = false -- another step became current: its card flashes when next drawn

local function settle()
    settling, settleToken = true, settleToken + 1
    local mine = settleToken
    Compat.After(SETTLE_SECONDS, function()
        if mine == settleToken then
            settling = false
        end
    end)
end

--- The current step may have changed: new baseline, announce it; if it did, forget old live
--- results.
advanced = function()
    local step, run = currentStep()
    local index = step and step.index
    if index ~= lastCurrent then
        flashDue = lastCurrent ~= nil and index ~= nil -- not when a plan is just followed
        lastCurrent, live = index, {}
        settle()
    end
    note = nil
    rebase(step)
    if step then
        announce(step)
    elseif run then
        local waiting, left = ns.Run.NextWait(run, Compat.Now())
        if waiting then
            ns.Notice(string.format("Nothing to do until %s is ready %s (step %d). Chat will remind you.",
                recipeText(waiting), inTime(left), waiting.index))
        else
            ns.Notice("Plan finished. Menu > Replan (step panel) for a new one.")
        end
    end
    scheduleReminder()
    if ns.PlanWindow then
        ns.PlanWindow.Render() -- its "following" count
    end
end

--- Re-read the bag count for the current step and record progress.
local function recount()
    local step, run = currentStep()
    if not step or not (step.itemId or step.type == "collect") then
        return
    end
    if not track or track.index ~= step.index then
        rebase(step)
        return
    end
    if not tracking(step) then
        return
    end
    if ns.Run.Progress(run, step, track.doneBase + math.max(0, trackedDelta(step))) then
        ns.Notice(string.format("Step %d done: %s %d.", step.index, DONE_VERB[step.type] or "done", step.done))
        advanced()
    end
    render()
end

--- Check `step` against the listings loaded for its item. `current`: it is the step being
--- worked on, so a first look before buying may set its target.
local function checkListings(run, step, itemId, rows, full, current)
    local mixed
    rows, mixed = ns.Live.ForKey(rows, step.key)
    if step.type == "buy" then
        local remaining = math.max(0, step.plannedQty - step.done)
        local check = ns.Live.CheckBuy({ price = step.price, qty = remaining }, rows)
        live[step.index] = { check = check, mixed = mixed, full = full }
        -- Set the target from the first look only, before buying. After a purchase the window
        -- reloads the listings, sometimes before the purchase is counted and sometimes part-way,
        -- so later looks only report; the step ends at its target or when you press Done.
        if current and check.ok and step.done == 0 then
            ns.Run.Retarget(run, step, check.buyQty)
        end
    elseif step.type == "post" then
        local check = ns.Live.CheckPost(step, rows)
        live[step.index] = { check = check, mixed = mixed, full = full,
            deposit = Compat.CommodityDeposit(itemId, math.max(1, ns.Run.Sellable(run, step) - step.done), step.hours or 24) }
    end
end

--- The window loaded listings for `itemId`: check the current step against them.
local function onResults(itemId, rows, full)
    local step, run = currentStep()
    debug(string.format("results for %s: %d rows, %s", tostring(itemId), #rows, full and "all loaded" or "partial"))
    if not step then
        return
    end
    if step.itemId ~= itemId then
        local other = ns.Run.ReadyFor(run, itemId, side)
        if not other then
            local later = ns.Run.NextFor(run, itemId)
            note = later and StepPanel.Elsewhere(run, later) or nil
            render()
            return
        end
        if not Compat.AuctionHouseSelling() then
            -- Looking doesn't move you (3 Dec 2026, the user: opening a later step's item from
            -- the panel switched steps). Its live check shows when you open its row, and buying
            -- it makes it current (purchased).
            checkListings(run, other, itemId, rows, full, false)
            note = viewing ~= other.index and string.format("%s is for step %d: %s it and the panel moves there.",
                Style.ItemText(other.itemId, true), other.index, Style.Action(other.type, other.type)) or nil
            render()
            return
        end
        -- The item picked on the Sell tab to post: its post step becomes current, so the post
        -- is tracked. Plan order resumes when it's done.
        ns.Run.Focus(run, other)
        advanced()
        step = other
    end
    note = nil
    if side and step.where ~= side then
        return
    end
    checkListings(run, step, itemId, rows, full, true)
    render()
end

local function liveLines(step)
    local seen = live[step.index]
    if not seen then
        return {} -- the icon's tooltip says a click shows them
    end
    local c, lines = seen.check, {}
    if step.type == "buy" then
        if c.ok and not c.short then
            lines[1] = string.format("|cff20ff20Live:|r %d listed at or below %s.", c.available, money(step.price))
            lines[2] = string.format("Buy %d: total %s (%s each).", c.buyQty, money(c.cost), money(c.avg))
        elseif c.ok then
            lines[1] = string.format("|cffffcc00Live:|r only %d at or below %s.", c.available, money(step.price))
            lines[2] = string.format("Buy %d: total %s (%s each).", c.buyQty, money(c.cost), money(c.avg))
        elseif step.done > 0 then
            lines[1] = "|cff20ff20Live:|r nothing more at or below " .. money(step.price) .. "."
            lines[2] = "Press Done when finished."
        elseif c.lowest then
            lines[1] = string.format("|cffff5555Live:|r cheapest is %s, above your max %s.", money(c.lowest),
                money(step.price))
            lines[2] = "Skip, or wait for new listings."
        else
            lines[1] = "|cffff5555Live:|r none listed. Skip, or wait for new listings."
        end
    elseif step.type == "post" then
        local run = currentRun()
        local left = math.max(0, (run and ns.Run.Sellable(run, step) or step.qty) - step.done)
        if not c.ok then
            lines[#lines + 1] = string.format("|cffff5555Live:|r lowest is %s, under your break-even %s.",
                money(c.lowest), money(step.minPrice or 0))
            lines[#lines + 1] = string.format("Hold (Skip keeps them), or post at %s and wait.", money(c.price))
        elseif c.lowest then
            lines[#lines + 1] = string.format("|cff20ff20Live:|r lowest %s.", money(c.lowest))
            lines[#lines + 1] = string.format("Post %d at %s each for %d h.", left, money(c.price), step.hours or 24)
            if c.notLowest then
                lines[#lines + 1] = "Not the lowest: 0.9 x market value is the floor, so it may sell slower."
            end
        else
            lines[#lines + 1] = "|cff20ff20Live:|r none listed."
            lines[#lines + 1] = string.format("Post %d at %s each for %d h.", left, money(c.price), step.hours or 24)
        end
        if seen.deposit then
            lines[#lines + 1] = string.format("Deposit %s for %d h.", money(seen.deposit), step.hours or 24)
        end
    end
    if seen.mixed then
        lines[#lines + 1] = "|cff9d9d9d(Couldn't tell this item's variants apart; prices cover all of them.)|r"
    end
    if seen.full == false then
        lines[#lines + 1] = "|cff9d9d9d(Only the cheapest listings are loaded.)|r"
    end
    return lines
end

local VERB = { buy = "Bought", post = "Posted", vendor = "Sold", vendorbuy = "Bought", craft = "Crafted",
    collect = "Collected", learn = "Learned", train = "Trained" }

--- Why an item you opened isn't the step shown: it belongs to step N at the other house, to a
--- vendor, or to a step still waiting for another.
function StepPanel.Elsewhere(run, step)
    local name = Style.ItemText(step.itemId, true)
    if step.type == "vendor" then
        return string.format("%s is for step %d: %s it to a vendor.", name, step.index, Style.Action("vendor", "sell"))
    elseif side and step.where ~= side then
        return string.format("%s is for step %d: %s it at the %s.", name, step.index,
            Style.Action(step.type, step.type), placeName(step.where))
    end
    local blocker = ns.Run.Blocker(run, step)
    if blocker then
        return string.format("%s is for step %d, after step %d.", name, step.index, blocker.index)
    end
    return string.format("%s is for step %d.", name, step.index)
end

--- The step at the top of the panel, and the run: the current one, or, when nothing is to be
--- done now but a cooldown craft waits, that craft (its lines say when it's ready). Forgets the
--- other open step when it became this one or is gone.
local function topStep()
    local step, run = currentStep()
    if run and not step then
        step = ns.Run.NextWait(run, Compat.Now())
    end
    if viewing and (not (run and run.steps[viewing]) or (step and step.index == viewing)) then
        viewing = nil
    end
    return step, run
end

--- The state of a step other than the current one: done, skipped, ready, waiting for an earlier
--- step or for its cooldown; nil when nothing holds it back.
local function statusText(run, step)
    if step.status == "done" then
        return "|cff20ff20Done.|r"
    elseif step.status == "skipped" then
        return Style.Gray("Skipped.")
    end
    local blocker = ns.Run.Blocker(run, step)
    if blocker then
        return Style.Yellow("Waiting for step " .. blocker.index .. ".")
    end
    local left = ns.Run.WaitLeft(step, Compat.Now())
    if left then
        return Style.Yellow("Cooldown ready " .. inTime(left) .. ".")
    end
    return nil
end

--- The message lines under the figures (where to go, the live check, notes; for a step other
--- than the current one, its state and live check), and the step's item list, if it has one: { title, rows = { { itemId, text,
--- right } } }, drawn as rows like the plan window's (stripes, the item's tooltip on hover).
local function messageLines(run, step, isCurrent)
    local lines, list = {}, nil
    if not isCurrent then
        lines[1] = statusText(run, step) -- nil when it's ready: Do now says so
        if live[step.index] then -- you opened this step's item
            for _, l in ipairs(liveLines(step)) do
                lines[#lines + 1] = l
            end
        end
        return lines, nil
    end
    if step.type == "buy" or step.type == "post" then
        if not ahOpen then
            lines[#lines + 1] = "Open the " .. placeName(step.where) .. "."
        elseif side and side ~= step.where then
            lines[#lines + 1] = string.format("|cffff5555This step is at the %s; you're at the %s.|r",
                placeName(step.where), placeName(side))
        else
            local inBags = step.type == "post" and Compat.ItemCount(step.itemId) or 0
            if step.type == "post" and inBags < ns.Run.Sellable(run, step) - step.done then
                lines[#lines + 1] = string.format("|cffffcc00Only %d in your bags:|r collect your purchases from the"
                    .. " mailbox.", inBags)
            end
            for _, l in ipairs(liveLines(step)) do
                lines[#lines + 1] = l
            end
        end
    elseif step.type == "vendor" and not merchantOpen then
        lines[#lines + 1] = "Open any vendor."
    elseif step.type == "vendorbuy" and not merchantOpen then
        lines[#lines + 1] = "Open a vendor that sells it: trade goods vendors, or your profession's supplier."
    elseif step.type == "craft" then
        local wait = ns.Run.WaitLeft(step, Compat.Now())
        if wait then
            lines[#lines + 1] = Style.Yellow(string.format("%s is ready %s.", recipeText(step), inTime(wait)))
                .. " Nothing else to do until then; chat reminds you."
        elseif step.castNo then
            lines[#lines + 1] = string.format("Cast %d of %d: cast it now. Each cast is its own step, one per %s"
                .. " cooldown; chat reminds you when the next is ready.", step.castNo, step.casts,
                Style.Hours(step.cooldown))
        elseif step.recurring then
            lines[#lines + 1] = string.format("Cast it now, then again each time it's ready (every %s).",
                Style.Hours(step.cooldown))
        end
        if step.tool and step.toolFor then
            lines[#lines + 1] = string.format("A tool: %s needs it in your bags.", Style.RecipeName(step.toolFor))
        elseif step.reagentFor then
            lines[#lines + 1] = string.format("A reagent: leveling with %s uses them (too few on the AH, or dearer"
                .. " there).", Style.RecipeName(step.reagentFor))
        end
        for _, l in ipairs(toolLines(step.spellId)) do
            lines[#lines + 1] = l
        end
        -- Reagents in your bags for the casts left.
        local left, short = step.qty - step.done, false
        list = { title = string.format("Reagents for %d cast%s, in your bags:", left, left == 1 and "" or "s"),
            rows = {} }
        for _, r in ipairs(step.reagents or {}) do
            local needed = math.ceil(r.need / math.max(1, step.plannedQty or step.qty) * left)
            local n = Compat.ItemCount(r.itemId)
            short = short or n < needed
            list.rows[#list.rows + 1] = { itemId = r.itemId, text = Style.ItemText(r.itemId),
                right = string.format("%s%d/%d|r", n < needed and "|cffffcc00" or "|cff20ff20", math.min(n, needed), needed) }
        end
        if short then
            lines[#lines + 1] = Style.Yellow("Short of reagents: collect your purchases from the mailbox.")
        end
        if not wait then
            lines[#lines + 1] = "Craft them in your profession window; each cast counts."
        end
    elseif step.type == "level" then
        local seg, chance, rank = levelNow(step)
        if seg then
            lines[#lines + 1] = string.format("Craft %s now: %d%% chance of a point at skill %d.",
                Style.RecipeName(seg.spellId, seg.itemId), math.floor((chance or 0) * 100 + 0.5), rank)
            for _, l in ipairs(toolLines(seg.spellId)) do
                lines[#lines + 1] = l
            end
        end
        list = { title = "The way there (casts are expected counts):", rows = {} }
        for _, sg in ipairs(step.segments or {}) do
            if sg.to > rank then -- the ones behind you only take room
                list.rows[#list.rows + 1] = { itemId = sg.itemId, text = string.format("%d-%d  %s", sg.from, sg.to,
                    Style.RecipeName(sg.spellId, sg.itemId)), right = Style.Gray(sg.casts .. " casts") }
            end
        end
        lines[#lines + 1] = Style.Gray("The step follows your real skill; luck changes how many casts it takes.")
    elseif step.type == "rank" then
        local where, rule = Style.RankWhere(step)
        local name = Style.RankName(step)
        if step.how == "trainer" then
            lines[#lines + 1] = string.format("Talk to %s and train %s.",
                where or ("your " .. Style.ProfessionName(step.skillLine) .. " trainer"), name)
        elseif step.how == "book" and step.where == "bags" then
            lines[#lines + 1] = "Take the book from your mailbox, then right-click it in your bags."
        elseif step.how == "book" then
            lines[#lines + 1] = string.format("Buy %s from %s, then right-click it in your bags.",
                Style.ItemText(step.itemId, true), where or "its vendor")
        else
            lines[#lines + 1] = string.format("Take the quest %s from %s (level %d).", rule.quest or "?", where or "?",
                step.level or 0)
            if #(step.items or {}) > 0 then
                list = { title = "Hand in, from your bags:", rows = {} }
                for _, it in ipairs(step.items) do
                    local n = Compat.ItemCount(it.itemId)
                    list.rows[#list.rows + 1] = { itemId = it.itemId, text = Style.ItemText(it.itemId),
                        right = string.format("%s%d/%d|r", n < it.qty and "|cffffcc00" or "|cff20ff20",
                            math.min(n, it.qty), it.qty) }
                end
            end
        end
        if rule.note then
            lines[#lines + 1] = Style.Gray(rule.note .. ".")
        end
        lines[#lines + 1] = Style.Gray(string.format("Done when your %s maximum reaches %d.",
            Style.ProfessionName(step.skillLine), step.to))
    elseif step.type == "train" then
        lines[#lines + 1] = step.named and string.format("Talk to %s and train it.", Style.NpcPlace(step))
            or string.format("Talk to your %s trainer and train it.", Style.ProfessionName(step.skillLine))
    elseif step.type == "learn" then
        lines[#lines + 1] = Style.LearnHow(step)
    elseif step.type == "collect" then
        -- What's still to take (units gained in bags since the step began count as taken); the
        -- lines scroll when the list is long.
        list = { title = string.format("Open %s and take:", Style.CollectPlace(step.where)), rows = {} }
        for _, it in ipairs(step.items or {}) do
            local base = track and track.index == step.index and track.bases and track.bases[it.itemId]
            local taken = base and math.max(0, Compat.ItemCount(it.itemId) - base) or 0
            if taken < it.qty then
                list.rows[#list.rows + 1] = { itemId = it.itemId,
                    text = string.format("%d x %s", it.qty - taken, Style.ItemText(it.itemId)),
                    right = Style.Gray(Compat.ItemCount(it.itemId) .. " in bags") }
            end
        end
    elseif step.type == "travel" then
        -- What to bring: posts waiting at the destination whose items you've already bought.
        local take = { title = "Take with you:", rows = {} }
        for _, s in ipairs(run.steps) do
            if s.type == "post" and s.status == "todo" and s.where == step.where and not ns.Run.Blocker(run, s) then
                take.rows[#take.rows + 1] = { itemId = s.itemId, text = string.format("%d x %s", s.qty,
                    Style.ItemText(s.itemId)), right = Style.Gray(Compat.ItemCount(s.itemId) .. " in bags") }
            end
        end
        if #take.rows > 0 then
            list = take
        end
        -- What finishes the trip, by where it goes (location-aware planning, Part B; the user,
        -- 7 Dec 2026: a bank trip said "open an auctioneer").
        local done = step.where == "bank" and "Done when you open the bank."
            or step.where == "vendor" and "Done when you open the vendor's goods."
            or step.where == "trainer" and "Done when you talk to the trainer."
            or "Done when you open an auctioneer."
        lines[#lines + 1] = Style.Gray(done)
    end
    if note then
        lines[#lines + 1] = Style.Yellow(note)
    end
    if list and #list.rows == 0 then
        list = nil
    end
    return lines, list
end

local function daysText(days)
    days = math.ceil(days)
    return days .. (days == 1 and " day" or " days")
end

--- The step's key figures, as { label, value } (three at most).
local function figuresFor(step)
    local check = live[step.index] and live[step.index].check
    if step.type == "buy" then
        return {
            { "MAX PRICE", money(step.price) },
            -- As planned; the live check's lines say how many are listed and what they come to.
            { "TOTAL", step.avgBuy and money(step.avgBuy * step.qty) or "-" },
        }
    elseif step.type == "post" then
        return {
            { check and "POST AT (LIVE)" or "POST AT", money(check and check.price or step.price) },
            { "NOT BELOW", money(step.minPrice or 0) },
            { "DURATION", (step.hours or 24) .. " h" },
        }
    elseif step.type == "vendor" then
        return {
            { "PRICE EACH", money(step.price) },
            { "TOTAL", money(step.price * step.qty) },
        }
    elseif step.type == "vendorbuy" then
        return {
            { "PRICE EACH", money(step.price) },
            { "TOTAL", money(step.price * step.qty) },
        }
    elseif step.type == "craft" then
        -- The casts are in the headline and the count.
        local makes = math.floor(step.qty * (step.perCraft or 1))
        return {
            { "MAKES", makes ~= step.qty and tostring(makes) or "-" },
            { "COOLDOWN", step.cooldown and Style.Hours(step.cooldown) or "-" },
            { "TIME LEFT", Style.CastTime(step) or "-" },
        }
    elseif step.type == "collect" then
        return {} -- its items are a fact with a tooltip (stepView)
    elseif step.type == "level" then
        local seg, chance, rank = levelNow(step)
        return {
            { "SKILL", string.format("%d / %d", rank, step.to) },
            { "CRAFT", seg and Style.RecipeName(seg.spellId, seg.itemId) or "-" },
            { "CHANCE", chance and string.format("%d%%", math.floor(chance * 100 + 0.5)) or "-" },
            { "TIME LEFT", Style.CastTime(step) or "-" }, -- at the expected number of casts
        }
    elseif step.type == "rank" then
        return {
            { "COST", step.costKnown == false and Style.Gray("not seen") or money(step.price or 0) },
            { "MAXIMUM", string.format("%d to %d", step.from or 0, step.to) },
            { "LEVEL", tostring(step.level or "-") },
        }
    elseif step.type == "train" then
        return {
            { "COST", money(step.price or 0) },
            { "PER DAY", (step.perDay or 0) > 0 and money(step.perDay) or "-" },
            { "PAYS BACK", step.payback and daysText(step.payback) or "-" },
        }
    elseif step.type == "learn" then
        return {
            { "SKILL", tostring(step.level or "-") },
            { "PER DAY", (step.perDay or 0) > 0 and money(step.perDay) or "-" },
            { "PAYS BACK", step.payback and daysText(step.payback) or "-" },
        }
    end
    return {}
end

local LINK_COLOR = "|cff71d5ff" -- the game's spell link blue: something to point at

--- An open step's card, as data (StepPanel.View).
local function stepView(run, step, isCurrent)
    local body, list = messageLines(run, step, isCurrent)
    local view = { step = step, isCurrent = isCurrent, figures = figuresFor(step), body = body, list = list, sub = "" }
    -- Shown as rows under the figures: what a recipe earns, and the risk.
    view.facts = (step.type == "buy" or step.type == "vendorbuy") and step.teaches and Style.PaybackRows(step, COIN_Y)
        or {}
    if step.type == "collect" then
        local kinds = #(step.items or {})
        view.facts[1] = { "Items", LINK_COLOR .. step.qty .. (kinds > 1 and (" (" .. kinds .. " kinds)") or "") .. "|r",
            tip = ns.PlanWindow.DetailLines(step) }
    end
    if step.risk then
        local label, value, why = Style.RiskRow(step.risk, step)
        view.facts[#view.facts + 1] = { label, value, tip = why }
    end
    if step.type == "travel" then
        view.icon = ICON_TRAVEL
        view.head = Style.TravelText(step)
        local roundTrip = ForeverAHPlannerDB.settings and ForeverAHPlannerDB.settings.travelMinutes
        if step.estimated and step.minutes then
            view.sub = step.minutes < 1 and "< 1 min" or string.format("%d min", math.floor(step.minutes + 0.5))
        elseif step.where == "neutral" and roundTrip then
            view.sub = roundTrip .. " min round trip"
        end
        if step.where == "neutral" and not step.place then
            table.insert(body, 1, "Booty Bay, Gadgetzan or Everlook.")
        end
    elseif step.type == "collect" then
        view.icon = ICON_COLLECT
        view.head = string.format("%s %d item%s", Style.Action("collect"), step.qty, step.qty == 1 and "" or "s")
        view.sub = step.where == "bank" and ("Your bank" .. (step.place and (" in " .. step.place) or "")) or "Your mailbox"
    elseif step.type == "level" then
        local seg = levelNow(step)
        view.icon = seg and seg.itemId or ICON_ADDON
        view.head = string.format("%s %s to %d", Style.Action("level"), Style.ProfessionName(step.skillLine), step.to)
        view.recipe = seg and { spellId = seg.spellId, itemId = seg.itemId }
    elseif step.type == "rank" then
        local where = Style.RankWhere(step)
        view.icon = step.itemId or (step.items and step.items[1] and step.items[1].itemId) or ICON_ADDON
        view.head = Style.RankAction(step) .. " " .. Style.RankName(step)
        view.sub = step.where == "bags" and "Your bags" or where
            or "Your trainer"
    elseif step.type == "learn" or step.type == "train" then
        view.icon = step.itemId
        -- A link, like other steps' items, so a click puts it in chat or the box you're typing in
        -- (the AH's search): the recipe item to learn from, or a trainer's recipe spell.
        local link = step.type == "learn" and step.itemId and Compat.ItemLink(step.itemId)
            or step.type == "train" and step.spellId and Compat.SpellLink(step.spellId)
        view.head = Style.Action(step.type) .. " "
            .. (link or Style.RecipeName(step.spellId, step.type == "learn" and step.itemId or nil))
        view.sub = step.type == "learn" and SUBS.learn or Style.NpcPlace(step)
            or "Your trainer"
    else
        view.icon = step.itemId
        view.head = string.format("%s %d x %s", Style.Action(step.type), step.qty, Style.ItemText(step.itemId, true))
        if step.type == "craft" then
            view.recipe = step.spellId and { spellId = step.spellId, itemId = step.itemId }
        else
            view.sub = (step.type == "vendorbuy" and Style.NpcPlace(step)) or SUBS[step.type] or placeName(step.where)
        end
    end
    if #view.sub > SUB_CHARS then
        if not (isCurrent and (step.type == "rank" or step.type == "train")) then -- their lines name the trainer
            table.insert(body, 1, view.sub .. ".")
        end
        view.sub = ""
    end
    view.sub = "Step " .. step.index .. (view.sub ~= "" and ("  |  " .. view.sub) or "")
    if step.type == "level" then
        view.progress = { text = string.format("Skill %d of %d", step.from + step.done, step.to), done = step.done,
            total = step.qty }
    elseif VERB[step.type] then
        view.progress = { text = string.format("%s %d of %d", VERB[step.type], step.done, step.qty),
            done = step.done, total = step.qty }
    end
    return view
end

-- A Replan from the panel is building plans (StepPanel.ReplanNow): the spinner shows over the
-- dimmed steps and their buttons wait.
local replanning = false

--- The rows under the current step (`top`): the next ones in the order you'll reach them, the
--- open one with its card. A step opened from the plan window that isn't among them (further on,
--- or finished) goes last. Returns them and how many unfinished steps aren't listed.
local function nextRows(run, top)
    local rows, listed = {}, false
    for _, step in ipairs(ns.Run.Upcoming(run, Compat.Now(), top, ns.GetNextSteps())) do
        rows[#rows + 1] = { step = step }
        if step.index == viewing then
            rows[#rows].card = stepView(run, step, false)
            listed = true
        end
    end
    local finished, total = ns.Run.Counts(run)
    local more = total - finished - #rows - (top and 1 or 0)
    if viewing and not listed then
        local step = run.steps[viewing]
        rows[#rows + 1] = { step = step, card = stepView(run, step, false) }
        more = more - (step.status == "todo" and 1 or 0)
    end
    return rows, more
end

--- The plan's part of the view (StepPanel.View).
local function planView()
    local step, run = topStep()
    if not run then
        return { icon = ICON_ADDON, head = "No plan being followed", sub = "", figures = {},
            body = { "Open /fahp plans, pick a plan and press Follow." }, next = {}, more = 0 }
    end
    local finished, total = ns.Run.Counts(run)
    local view
    if step then
        view = stepView(run, step, true)
        if not replanning then
            view.replan = ns.Run.ReplanReason(run, ns.MarketDataAt(), Compat.PlayerMoney())
        end
    else
        view = { icon = ICON_ADDON, head = "Plan finished", sub = string.format("%d of %d steps done", finished, total),
            figures = {}, body = { Style.Yellow("Menu > Replan") .. " for a new one." } }
    end
    view.plan = { finished = finished, total = total }
    view.next, view.more = nextRows(run, step)
    return view
end

local ICON_SCAN = "Interface\\Icons\\INV_Misc_Spyglass_03"

--- The scan in progress, which takes the panel over (the user, 6 Dec 2026): what it's doing, a
--- bar, and which step comes back when it ends. `p` is Scanner.Progress().
local function scanView(p)
    local step, run = topStep()
    local v = { icon = ICON_SCAN, head = "Scanning the " .. p.label, sub = "Keep the auction window open",
        body = {}, next = {}, more = 0 }
    if run then
        local finished, total = ns.Run.Counts(run)
        v.plan = { finished = finished, total = total }
        v.next, v.more = nextRows(run, step) -- they stay, dimmed
    end
    v.figures = {
        { "AUCTIONS", p.n > 0 and tostring(p.n) or "-" },
        { "READ", p.n > 0 and string.format("%d%%", math.floor(100 * p.read / p.n)) or "-" },
        { "LOADING", p.state == "loading" and tostring(p.pending) or "-" },
    }
    if p.state == "throttle" then
        v.progress = { text = "Waiting for the auction house", done = 0, total = 1 }
        v.body[1] = "The auction house is busy with other requests; the scan starts when it's free."
    elseif p.state == "requested" then
        v.progress = { text = "Waiting for the auction list", done = 0, total = 1 }
        v.body[1] = "Asked for every auction here. The answer takes a few seconds (up to 90)."
    elseif p.state == "reading" then
        v.progress = { text = string.format("Read %d of %d", p.read, p.n), done = p.read, total = p.n }
        v.body[1] = "Reading the auctions."
    else
        v.progress = { text = string.format("Loading %d item%s", p.pending, p.pending == 1 and "" or "s"),
            done = math.max(0, p.n - p.pending), total = math.max(1, p.n) }
        v.body[1] = "Loading item data the game hasn't seen yet for the last few auctions."
    end
    v.body[#v.body + 1] = Style.Gray(step and string.format("Step %d comes back when the scan is done.", step.index)
        or "The panel goes back to your plan when the scan is done.")
    return v
end

--- Everything the panel shows, as data (the frame only draws it; the tests read it too). The
--- top card, the current step: { step (nil: none), isCurrent, icon (item id or texture path), head,
---   sub, recipe = { spellId, itemId } for the "Open recipe" link after it, or nil,
---   figures = { { label, value } }, facts = more of them, `tip` = tooltip lines, or nil, progress = { text, done, total } or nil,
---   body = { lines }, list = { title, rows = { { itemId, text, right } } } or nil (an item list,
---   drawn as rows) }, and with it plan = { finished, total } or nil, replan = why a replan would
--- help or nil, next = { { step, card = the open one's card or nil } }, more = steps not listed.
--- A scan in progress shows instead of the current step until it ends (scanView).
function StepPanel.View()
    local p = ns.Scanner and ns.Scanner.Progress()
    if p then
        return scanView(p)
    end
    return planView()
end

--- The panel's message lines (also used by /fahp step without a plan).
function StepPanel.Lines()
    local v = StepPanel.View()
    local lines = { v.head }
    if v.list then
        lines[#lines + 1] = v.list.title
        for _, r in ipairs(v.list.rows) do
            lines[#lines + 1] = r.text
        end
    end
    for _, l in ipairs(v.body) do
        lines[#lines + 1] = l
    end
    for _, f in ipairs(v.facts or {}) do
        lines[#lines + 1] = f[1] .. ": " .. f[2]
    end
    if v.replan then
        lines[#lines + 1] = "Replan suggested: " .. v.replan .. "."
    end
    return lines
end

local function setShown(widget, shown)
    if shown then
        widget:Show()
    else
        widget:Hide()
    end
end

local LINE_COLOR, BRIGHT_COLOR = { 0.8, 0.8, 0.8 }, { 1, 1, 1 } -- the tracker's lines, and hovered
local HEAD_COLOR = { 1, 0.82, 0 }
local function paint(fontString, color)
    fontString:SetTextColor(color[1], color[2], color[3])
end

-- Border colors: the step you're on, another open one, a row, a row under the mouse.
local CURRENT_EDGE, OPEN_EDGE = { 1, 0.82, 0, 0.6 }, { 0.8, 0.8, 0.8, 0.45 }
local ROW_EDGE, HOVER_EDGE = { 0.8, 0.8, 0.8, 0.2 }, { 0.8, 0.8, 0.8, 0.6 }

--- A thin border on `f`, `beside` px past its sides and `over` px past its top and bottom. Returns
--- its four lines, for paintEdges.
local function addEdges(f, beside, over)
    local edges = {}
    for _, e in ipairs({ { "TOPLEFT", "TOPRIGHT" }, { "BOTTOMLEFT", "BOTTOMRIGHT" }, { "TOPLEFT", "BOTTOMLEFT" },
        { "TOPRIGHT", "BOTTOMRIGHT" } }) do
        local line = f:CreateTexture(nil, "BORDER")
        for _, corner in ipairs(e) do
            line:SetPoint(corner, f, corner, corner:find("LEFT") and -beside or beside, corner:find("TOP") and over or -over)
        end
        line:SetSize(1, 1) -- its length comes from the two corners
        edges[#edges + 1] = line
    end
    return edges
end

local function paintEdges(edges, color)
    for _, line in ipairs(edges) do
        line:SetColorTexture(color[1], color[2], color[3], color[4])
    end
end

--- A text button without a box, as the quest tracker's lines are: `font` (default the gold
--- buttons'), white on hover.
local function textButton(parent, label, onClick, font)
    local b = CreateFrame("Button", nil, parent)
    b:SetHeight(BUTTON_HEIGHT)
    b:SetNormalFontObject(font or "GameFontNormal")
    b:SetHighlightFontObject("GameFontHighlight")
    b:SetDisabledFontObject("GameFontDisable")
    b:SetText(label)
    b:SetScript("OnClick", onClick)
    return b
end

--- Row `i` of a card's item list, made on first use: name, and a count on the right; the item's
--- tooltip on hover, Shift-click links it, the wheel moves through a long list.
local function listRow(card, i)
    local row = card.listRows[i]
    if row then
        return row
    end
    row = CreateFrame("Button", nil, card)
    row:SetWidth(TEXT_WIDTH)
    row.right = row:CreateFontString(nil, "OVERLAY", Compat.TrackerFonts())
    row.right:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
    row.left = row:CreateFontString(nil, "OVERLAY", Compat.TrackerFonts())
    row.left:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
    row.left:SetJustifyH("LEFT")
    row.left:SetWordWrap(false)
    paint(row.left, LINE_COLOR)
    row:SetScript("OnEnter", function(self)
        paint(self.left, BRIGHT_COLOR)
        if self.itemId then
            Compat.ShowTooltip(self, self.itemId, {})
        end
    end)
    row:SetScript("OnLeave", function(self)
        paint(self.left, LINE_COLOR)
        Compat.HideTooltip()
    end)
    row:SetScript("OnClick", function(self)
        if self.itemId and Compat.ShiftDown() then
            Compat.InsertItemLink(self.itemId)
        end
    end)
    row:SetScript("OnMouseWheel", function(_, delta)
        card.listOffset = card.listOffset - delta -- render keeps it within the list
        Compat.HideTooltip()
        render()
    end)
    card.listRows[i] = row
    return row
end

--- A text block on `card` in the tracker's line look.
local function textBlock(card, font)
    local fs = card:CreateFontString(nil, "OVERLAY", font)
    fs:SetJustifyH("LEFT")
    fs:SetJustifyV("TOP")
    fs:SetSpacing(3)
    paint(fs, LINE_COLOR)
    return fs
end

--- Set a text block's text: spaced lines, but none with coins in it (COIN_Y).
local function setText(fs, text)
    fs:SetSpacing(text:find("|T", 1, true) and 0 or 3)
    fs:SetText(text)
end

--- Over a fact that has more to say: a line under it shows it can be pointed at (brighter when it
--- is), and its tooltip is the rest.
local function factHover(card)
    local b = CreateFrame("Button", nil, card)
    b.lines = {}
    b:SetFrameLevel((card:GetFrameLevel() or 0) + 3)
    local line = b:CreateTexture(nil, "ARTWORK")
    line:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 0, 0)
    line:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 0, 0)
    line:SetHeight(1)
    line:SetColorTexture(0.44, 0.84, 1, 0.5)
    b:SetScript("OnEnter", function(self)
        line:SetColorTexture(0.44, 0.84, 1, 1)
        Compat.ShowTooltip(self, nil, self.lines)
    end)
    b:SetScript("OnLeave", function()
        line:SetColorTexture(0.44, 0.84, 1, 0.5)
        Compat.HideTooltip()
    end)
    return b
end

--- The card's facts as two columns, labels in gray (the user, 22 Dec 2026: as sentences they were
--- hard to scan): the figures that have a value, then `v.facts`. From `y` down; returns the
--- bottom.
local function drawFacts(card, v, y)
    local rows, column = {}, 0
    for _, f in ipairs(v.figures) do
        if f[2] ~= "-" then
            rows[#rows + 1] = { f[1]:sub(1, 1) .. f[1]:sub(2):lower(), f[2] }
        end
    end
    for _, f in ipairs(v.facts or {}) do
        rows[#rows + 1] = f
    end
    for i, f in ipairs(rows) do
        if not card.facts[i] then
            local font = Compat.TrackerFonts()
            card.facts[i] = { label = textBlock(card, font), value = textBlock(card, font), hover = factHover(card) }
        end
        card.facts[i].label:SetText(Style.Gray(f[1]))
        column = math.max(column, card.facts[i].label:GetStringWidth() or 0)
    end
    column = column + 10
    for i, f in ipairs(rows) do
        local fact = card.facts[i]
        fact.label:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_LEFT, -y)
        fact.value:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_LEFT + column, -y)
        fact.value:SetWidth(TEXT_WIDTH - column)
        setText(fact.value, f[2])
        fact.hover.lines = f.tip or {}
        fact.hover:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_LEFT + column, -y + 1)
        fact.hover:SetSize(math.max(1, math.min(fact.value:GetStringWidth() or 0, TEXT_WIDTH - column)),
            fact.value:GetStringHeight() + 3)
        setShown(fact.hover, f.tip ~= nil)
        y = y + fact.value:GetStringHeight() + LINE_GAP
    end
    for i = #rows + 1, #card.facts do
        card.facts[i].label:SetText("")
        card.facts[i].value:SetText("")
        card.facts[i].hover:Hide()
    end
    return y
end

--- The card's message lines from `y` down; returns the bottom.
local function drawLines(card, lines, y)
    for i, line in ipairs(lines) do
        local fs = card.lines[i]
        if not fs then
            fs = textBlock(card, (Compat.TrackerFonts()))
            fs:SetWidth(TEXT_WIDTH)
            card.lines[i] = fs
        end
        setText(fs, line)
        fs:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_LEFT, -y)
        y = y + fs:GetStringHeight() + LINE_GAP
    end
    for i = #lines + 1, #card.lines do
        card.lines[i]:SetText("")
    end
    return y
end

--- Draw `v` (a card of StepPanel.View) on `card`, `top` px down the panel, its buttons off while
--- `busy`. Returns the height of its border, whose top is at `top`.
local function drawCard(card, v, top, busy)
    local step = v.step
    local index = step and step.index or 0
    if card.drawnFor ~= index then
        card.drawnFor, card.listOffset = index, 0 -- another step: its list from the start
    end
    card.step, card.view = step, v
    card:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -(top + CARD_PAD))
    card.itemId = type(v.icon) == "number" and v.icon or nil
    card.icon.tex:SetTexture(card.itemId and Compat.ItemIcon(v.icon) or v.icon)
    -- The step in the header font, or the lines' when that's too long for one line; it wraps
    -- rather than lose the item's name.
    local lineFont, headFont = Compat.TrackerFonts()
    local headWidth = TEXT_WIDTH - (card.close and 20 or 0)
    -- Only the current step's is large and gold: another open one keeps the rows' size.
    card.head:SetFontObject(card.close and lineFont or headFont)
    card.head:SetWidth(headWidth)
    card.head:SetText(v.head)
    if (card.head:GetUnboundedStringWidth() or 0) > headWidth then
        card.head:SetFontObject(lineFont)
    end
    paint(card.head, card.close and BRIGHT_COLOR or HEAD_COLOR) -- the fonts bring their own colors
    -- The headline's button covers its text, only when the step has something to link.
    card.headButton:SetWidth(math.max(1, math.min(card.head:GetUnboundedStringWidth() or 0, headWidth)))
    setShown(card.headButton, card.itemId ~= nil or (step ~= nil and step.type == "train"))
    -- Under it, where the step happens, and its buttons: Done and Skip on the current step; Do now
    -- and Skip on another; Undo on a finished one.
    local open = step ~= nil and step.status == "todo"
    card.sub:SetText(v.sub ~= "" and Style.Gray(v.sub) or "")
    card.act:SetText(step and not open and "Undo" or (v.isCurrent or not step) and "Done" or "Do now")
    card.act:SetEnabled(step ~= nil and not busy)
    card.skip:SetEnabled(open and not busy)
    setShown(card.act, step ~= nil)
    setShown(card.skip, open)
    setShown(card.split, open)
    card.act:SetWidth(math.max(1, card.act:GetTextWidth() or 0))
    card.act:ClearAllPoints()
    if open then
        card.act:SetPoint("RIGHT", card.split, "LEFT", -BUTTON_GAP, 0)
    else
        card.act:SetPoint("TOPRIGHT", card.skip, "TOPRIGHT", 0, 0) -- Undo alone
    end
    local subTop = card.head:GetStringHeight() + 3
    card.sub:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_LEFT, -subTop - 1)
    -- After it, a craft's link to its recipe.
    setShown(card.recipeBar, v.recipe ~= nil)
    setShown(card.recipeText, v.recipe ~= nil)
    setShown(card.recipe, v.recipe ~= nil)
    if v.recipe then
        card.recipeBar:SetPoint("TOPLEFT", card.sub, "TOPLEFT", (card.sub:GetStringWidth() or 0) + 7, 0)
        card.recipe:SetSize(math.max(1, card.recipeText:GetStringWidth() or 0), (card.recipeText:GetStringHeight() or 0) + 2)
        card.recipe.lines = { "Open recipe", Style.Gray("Shows " .. Style.RecipeName(v.recipe.spellId, v.recipe.itemId)
            .. " in your profession window.") }
    end
    card.skip:SetPoint("TOPRIGHT", card, "TOPRIGHT", 0, -subTop + 1)
    if card.close then
        card.close:SetHeight(CARD_PAD + subTop + BUTTON_HEIGHT)
    end
    local y = subTop + ((step or v.sub ~= "") and BUTTON_HEIGHT or LINE_GAP)

    -- What to know first: how far along, then the figures and what else is known.
    local count = v.progress and (not step or v.progress.total > 1) -- "Learned 0 of 1" says nothing
    card.progress:SetText(count and ("- " .. v.progress.text) or "")
    if count then
        card.progress:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_LEFT, -y)
        y = y + card.progress:GetStringHeight() + LINE_GAP
    end
    y = drawFacts(card, v, y)

    -- The item list under its title, LIST_MAX rows of it.
    local rows = v.list and v.list.rows or {}
    card.listTitle:SetText(v.list and v.list.title or "")
    if v.list then
        card.listTitle:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_LEFT, -y)
        y = y + card.listTitle:GetStringHeight() + LINE_GAP
    end
    card.listOffset = math.max(0, math.min(card.listOffset, #rows - LIST_MAX))
    local shown = math.min(#rows, LIST_MAX)
    for i = 1, shown do
        local row, entry = listRow(card, i), rows[i + card.listOffset]
        row.itemId = entry.itemId
        row.left:SetText(entry.text)
        row.right:SetText(entry.right or "")
        row.left:SetWidth(TEXT_WIDTH - (row.right:GetStringWidth() or 0) - 8)
        row:EnableMouseWheel(#rows > LIST_MAX) -- else the wheel stays the camera's
        local height = row.left:GetStringHeight()
        row:SetHeight(height)
        row:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_LEFT, -y)
        row:Show()
        y = y + height + LINE_GAP
    end
    for i = shown + 1, #card.listRows do
        card.listRows[i]:Hide()
    end
    card.listMore:SetText(#rows > LIST_MAX and Style.Gray(string.format("%d-%d of %d (mouse wheel over the list)",
        card.listOffset + 1, card.listOffset + shown, #rows)) or "")
    if #rows > LIST_MAX then
        card.listMore:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_LEFT, -y)
        y = y + card.listMore:GetStringHeight() + LINE_GAP
    end

    y = drawLines(card, v.body, y)
    y = y - LINE_GAP -- none after the last block
    card:SetHeight(y)
    card:Show()
    return y + 2 * CARD_PAD
end

--- Open step `index` under the current one, or close it when it's the one open.
local function toggleOpen(index)
    viewing = viewing ~= index and index or nil
    render()
end

--- Row `i` under the current step, made on first use: number, title and its one value.
local function nextRow(i)
    local row = frame.rows[i]
    if row then
        return row
    end
    row = CreateFrame("Button", nil, frame)
    row.isNextRow = true
    row:SetWidth(WIDTH + 2 * BOX_SIDE)
    row.edges = addEdges(row, 0, 0)
    paintEdges(row.edges, ROW_EDGE)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row.number = row:CreateFontString(nil, "OVERLAY", Compat.TrackerFonts())
    row.number:SetPoint("TOPRIGHT", row, "TOPLEFT", BOX_SIDE + TEXT_LEFT - 6, -ROW_PAD)
    row.value = row:CreateFontString(nil, "OVERLAY", Compat.TrackerFonts())
    row.value:SetPoint("TOPRIGHT", row, "TOPRIGHT", -BOX_SIDE, -ROW_PAD)
    row.title = row:CreateFontString(nil, "OVERLAY", Compat.TrackerFonts())
    row.title:SetPoint("TOPLEFT", row, "TOPLEFT", BOX_SIDE + TEXT_LEFT, -ROW_PAD)
    row.title:SetJustifyH("LEFT")
    row.title:SetWordWrap(false)
    paint(row.title, LINE_COLOR)
    row:SetScript("OnEnter", function(self)
        paint(self.title, BRIGHT_COLOR)
        paintEdges(self.edges, HOVER_EDGE)
        Compat.ShowTooltip(self, self.step.itemId, ns.PlanWindow.DetailLines(self.step))
    end)
    row:SetScript("OnLeave", function(self)
        paint(self.title, LINE_COLOR)
        paintEdges(self.edges, ROW_EDGE)
        Compat.HideTooltip()
    end)
    row:SetScript("OnClick", function(self, mouse)
        if mouse == "RightButton" then
            Compat.ContextMenu(self, StepPanel.RowMenuItems(self.step))
        elseif Compat.ShiftDown() then
            linkStep(self.step)
        else
            Compat.HideTooltip()
            toggleOpen(self.step.index)
        end
    end)
    frame.rows[i] = row
    return row
end

--- Draw `step` on collapsed row `row`, `top` px down the panel. Returns the row's height.
local function drawRow(row, step, top, busy)
    row.step = step
    row:SetPoint("TOPLEFT", frame, "TOPLEFT", -BOX_SIDE, -top)
    row.number:SetText(Style.Gray(tostring(step.index)))
    local partly = (step.done or 0) > 0 and (step.qty or 0) > 0
    row.title:SetText(Style.StepTitle(step) .. (partly and Style.Gray(string.format("  %d/%d", step.done, step.qty)) or ""))
    row.value:SetText(Style.StepValue(step, COIN_Y))
    row.title:SetWidth(TEXT_WIDTH - (row.value:GetStringWidth() or 0) - 8)
    local height = row.title:GetStringHeight() + 2 * ROW_PAD
    row:SetHeight(height)
    row:SetAlpha(busy and 0.35 or 1)
    row:SetEnabled(not busy)
    row:Show()
    return height
end

--- Under the header: the current step, the replan line, the next steps. Returns the bottom.
local function drawSteps(v, busy)
    local top = HEADER_HEIGHT + LINE_GAP
    top = top + drawCard(frame.current, v, top, busy) + BOX_GAP
    if v.replan then
        top = top + LINE_GAP
        frame.notice.label:SetText(Style.Yellow("Replan suggested: " .. v.replan))
        frame.notice.reason = v.replan
        local height = frame.notice.label:GetStringHeight()
        frame.notice:SetPoint("TOPLEFT", frame, "TOPLEFT", TEXT_LEFT, -top)
        frame.notice:SetHeight(height)
        top = top + height + LINE_GAP + BOX_GAP
    end
    local used, opened = 0, false
    for _, entry in ipairs(v.next) do
        if entry.card then
            opened = true
            top = top + drawCard(frame.other, entry.card, top, busy) + BOX_GAP
        else
            used = used + 1
            top = top + drawRow(nextRow(used), entry.step, top, busy) + BOX_GAP
        end
    end
    for i = used + 1, #frame.rows do
        frame.rows[i]:Hide()
    end
    if not opened then
        frame.other:Hide()
    end
    if v.more > 0 then
        frame.more:SetText(string.format("+ %d more step%s", v.more, v.more == 1 and "" or "s"))
        frame.more:SetWidth(math.max(1, frame.more:GetTextWidth() or 0))
        frame.more:SetPoint("TOPLEFT", frame, "TOPLEFT", TEXT_LEFT, -top)
        top = top + BUTTON_HEIGHT
    end
    return top
end

render = function()
    if not (frame and frame:IsShown()) then
        return
    end
    local v = StepPanel.View()
    -- While a scan shows or a Replan builds, the steps' buttons are off: they'd act on a step you
    -- can't see, or one about to be replaced.
    local busy = (ns.Scanner and ns.Scanner.Busy()) or replanning
    local folded = ui().stepFolded == true -- only the header, as the quest tracker folds
    frame.title:SetText(StepPanel.Title())
    local art = folded and "ui-questtrackerbutton-expand-all" or "ui-questtrackerbutton-collapse-all"
    frame.fold:SetNormalAtlas(art)
    frame.fold:SetPushedAtlas(art .. "-pressed")
    setShown(frame.notice, v.replan ~= nil and not folded)
    setShown(frame.more, v.more > 0 and not folded)
    setShown(frame.spinner, replanning and not folded)
    if folded then
        frame.current:Hide()
        frame.other:Hide()
        for _, row in ipairs(frame.rows) do
            row:Hide()
        end
        frame:SetHeight(HEADER_HEIGHT)
        return
    end
    frame:SetHeight(drawSteps(v, busy))
    frame.current:SetAlpha(replanning and 0.35 or 1)
    if flashDue then
        flashDue = false
        frame.current.flash:Stop()
        frame.current.flash:Play()
    end
    frame.other:SetAlpha(busy and 0.35 or 1)
end

--- Redraw soon: item names arrive from the server several at once.
local renderPending = false
local function renderSoon()
    if not renderPending then
        renderPending = true
        Compat.After(0.1, function()
            renderPending = false
            render()
        end)
    end
end

--- Redraw (e.g. after /fahp coins).
function StepPanel.Render()
    render()
end

--- The panel's title: the plan and how far along it is, e.g. "Quickest gold - 6 of 36" ("... -
--- scanning" while a scan has the panel).
function StepPanel.Title()
    local step, run = topStep()
    if ns.Scanner and ns.Scanner.Busy() then
        return (run and run.title or "Forever AH Planner") .. " - scanning"
    elseif not run then
        return "Forever AH Planner"
    elseif not step then
        return run.title .. " - finished"
    end
    return string.format("%s - %d of %d", run.title, ns.Run.Counts(run))
end

--- Finish `step` of the followed plan with `fn(run, step)` (done or skipped), and close it if it
--- was open under the current one.
local function act(step, fn)
    local run = currentRun()
    if run and step and run.steps[step.index] == step and step.status == "todo" then
        fn(run, step)
        if viewing == step.index then
            viewing = nil
        end
        advanced()
        render()
    end
end

local function markDone(step)
    act(step, function(run)
        ns.Run.Complete(run, step, true)
    end)
end

local function skipStep(step)
    act(step, function(run)
        ns.Run.Skip(run, step)
        if step.type == "buy" and step.key then
            -- Don't plan it again from the same data (its cheap listings were gone).
            local state = ns.CharState()
            state.skipped = state.skipped or {}
            state.skipped[step.key .. "@" .. step.where] = Compat.Now()
            ns.Notice(string.format("Skipped %s: new plans leave it out at the %s until newer data loads.",
                Style.ItemText(step.itemId, true), placeName(step.where)))
        end
    end)
end

--- Make `step` the current one, even one still waiting for others.
local function doNow(step)
    act(step, function(run)
        local blocker = ns.Run.Blocker(run, step)
        if blocker then
            ns.Notice(string.format("Step %d was waiting for step %d; doing it now anyway.", step.index,
                blocker.index))
        end
        ns.Run.Focus(run, step)
    end)
end

--- Reopen step `index` of the plan you follow, marked done or skipped by mistake, with the steps
--- that marking skipped or capped (Run.Undo). A skipped buy may be planned again. Learn, Rank and
--- Level steps the game shows done finish again at once.
function StepPanel.Undo(index)
    local run = currentRun()
    local step = run and run.steps[index]
    if not (step and ns.Run.Undo(run, step)) then
        return
    end
    local state = ns.CharState()
    if step.type == "buy" and step.key and state.skipped then
        state.skipped[step.key .. "@" .. step.where] = nil
    end
    currentStep() -- skill and recipe readings finish what the game shows done
    if step.status == "todo" then
        ns.Notice(string.format("Step %d reopened.", index))
    else
        ns.Notice(string.format("Step %d is done: the game shows it (your skill or recipes).", index))
    end
    if viewing == index then
        viewing = nil
    end
    advanced()
    render()
end

--- Open (or close) the plan window, on the plan you follow.
local function openPlans()
    local following = StepPanel.Following()
    local ok, err = ns.PlanWindow.Toggle(following and following.kind)
    if not ok then
        Compat.Print("The plan window failed to open (" .. tostring(err) .. "). /fahp plans chat prints them.")
    end
end

--- What a right-click on a step under the current one offers.
function StepPanel.RowMenuItems(step)
    if step.status ~= "todo" then
        return { { text = "Undo step " .. step.index, onClick = function() StepPanel.Undo(step.index) end } }
    end
    return {
        { text = "Do step " .. step.index .. " now", onClick = function() doNow(step) end },
        { text = "Mark done", onClick = function() markDone(step) end },
        { text = "Skip", onClick = function() skipStep(step) end },
    }
end

--- The Menu button's entries, greyed out when they don't apply.
function StepPanel.MenuItems()
    local run = currentRun()
    local last = run and ns.Run.LastFinished(run)
    return {
        { text = "Plans", onClick = openPlans },
        { text = last and ("Undo step " .. last.index) or "Undo the last step",
            enabled = last ~= nil and not (ns.Scanner and ns.Scanner.Busy()) and not replanning,
            onClick = function()
                StepPanel.Undo(last.index)
            end },
        { text = "Scan the AH", enabled = ahOpen and not ns.Scanner.Busy(), onClick = function()
            ns.Scanner.Start()
        end },
        { text = "Replan", enabled = run ~= nil and not ns.PlansBuilding(), onClick = function()
            StepPanel.ReplanNow()
        end },
        { text = "Reload data", onClick = function()
            ns.PlanWindow.ReloadData()
        end },
        { divider = true },
        { text = "Stop following", enabled = run ~= nil, onClick = function()
            StepPanel.Stop()
        end },
        { text = "Hide the steps", onClick = function()
            StepPanel.ToggleShown()
            ns.Notice("Steps hidden: /fahp step, or Steps in the plan window, shows them again.")
        end },
    }
end

function StepPanel.OpenMenu(owner)
    if not Compat.ContextMenu(owner, StepPanel.MenuItems()) then
        Compat.Print("Menus aren't available on this client: /fahp plans, /fahp step, /fahp stop.")
    end
end

--- An open step's widgets (drawCard fills and places them). `closes`: the card of a step other
--- than the current one, which a click on its header closes.
local function createCard(f, closes)
    local lineFont, headFont = Compat.TrackerFonts()
    local card = CreateFrame("Frame", nil, f)
    card:SetSize(WIDTH, 1)
    card.listOffset, card.close = 0, false
    local level = card:GetFrameLevel() or 0
    paintEdges(addEdges(card, BOX_SIDE, CARD_PAD), closes and OPEN_EDGE or CURRENT_EDGE)
    if not closes then
        -- A gold glow that fades in a second, when a step becomes the current one: steps finish on
        -- their own, and the rest moving up is easy to miss.
        local glow = card:CreateTexture(nil, "BACKGROUND")
        glow:SetPoint("TOPLEFT", card, "TOPLEFT", -BOX_SIDE, CARD_PAD)
        glow:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", BOX_SIDE, -CARD_PAD)
        glow:SetColorTexture(1, 0.82, 0, 1)
        glow:SetAlpha(0)
        card.flash = glow:CreateAnimationGroup()
        local fade = card.flash:CreateAnimation("Alpha")
        fade:SetFromAlpha(0.4)
        fade:SetToAlpha(0)
        fade:SetDuration(1)
        fade:SetSmoothing("OUT")
    end
    if closes then
        -- Behind the icon, the item's name and the buttons, which keep their own clicks.
        local close = CreateFrame("Button", nil, card)
        close:SetPoint("TOPLEFT", card, "TOPLEFT", -BOX_SIDE, CARD_PAD)
        close:SetPoint("TOPRIGHT", card, "TOPRIGHT", BOX_SIDE, CARD_PAD)
        close:SetFrameLevel(level + 1)
        close:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        local minus = close:CreateTexture(nil, "ARTWORK")
        minus:SetSize(16, 16)
        minus:SetPoint("TOPRIGHT", card, "TOPRIGHT", 0, 1)
        minus:SetAtlas("ui-questtrackerbutton-secondary-collapse")
        close:SetScript("OnClick", function(self, mouse)
            if mouse == "RightButton" then
                Compat.ContextMenu(self, StepPanel.RowMenuItems(card.step))
            else
                Compat.HideTooltip()
                toggleOpen(card.step.index)
            end
        end)
        Style.Tooltip(close, function() return "Step " .. card.step.index end, "Click to close it.")
        card.close = close
    end

    -- The item's icon, in the column before the text (its tooltip on hover).
    local icon = CreateFrame("Button", nil, card)
    icon:SetSize(ICON_SIZE, ICON_SIZE)
    icon:SetPoint("TOPLEFT", card, "TOPLEFT", 0, 1)
    icon:SetFrameLevel(level + 3)
    icon.tex = icon:CreateTexture(nil, "ARTWORK")
    icon.tex:SetAllPoints()
    icon:SetScript("OnEnter", function(self)
        if card.itemId then
            -- The item's own tooltip, then what a click does.
            Compat.ShowTooltip(self, card.itemId, { Style.Gray(ahOpen and "Click: show its listings in the auction window."
                or "At the AH, click to show its listings.") })
        else
            Compat.ShowTooltip(self, nil, { StepPanel.Title(), card.view.head }) -- a trip, or no plan
        end
    end)
    icon:SetScript("OnLeave", Compat.HideTooltip)
    icon:SetScript("OnClick", function()
        -- Shift-click links the item, as on an item in your bags (11 Dec 2026, the user: shift-
        -- clicking the recipe's icon never linked it; the icon only showed its listings).
        if Compat.ShiftDown() then
            linkStep(card.step)
            return
        end
        showInAH(card.step)
    end)
    card.icon = icon

    local function text(key, font, width)
        card[key] = textBlock(card, font)
        card[key]:SetWidth(width)
        return card[key]
    end
    text("head", headFont, TEXT_WIDTH):SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_LEFT, 0)
    -- A button over the headline (sized to its text in drawCard): a click, Shift or not, links the
    -- step's item; hovering shows the item. The headline's own hyperlink never got its clicks in
    -- game (11 Dec 2026, the user: shift-clicking [Recipe: Elixir of Minor Agility] in the title
    -- never linked it, the icon did).
    local headButton = CreateFrame("Button", nil, card)
    headButton:SetPoint("TOPLEFT", card.head, "TOPLEFT", 0, 1)
    headButton:SetPoint("BOTTOM", card.head, "BOTTOM", 0, 0)
    headButton:SetFrameLevel(level + 3)
    headButton:SetScript("OnClick", function()
        linkStep(card.step)
    end)
    headButton:SetScript("OnEnter", function(self)
        if card.itemId then
            Compat.ShowTooltip(self, card.itemId, { Style.Gray("Click: link it (chat, the box you're typing in,"
                .. " or the AH's search).") })
        else
            Compat.ShowTooltip(self, nil, { StepPanel.Title(), Style.Gray("Click: link its recipe in chat.") })
        end
    end)
    headButton:SetScript("OnLeave", Compat.HideTooltip)
    card.headButton = headButton

    text("sub", "GameFontHighlightSmall", TEXT_WIDTH - BUTTONS_WIDTH):SetWordWrap(false)
    -- "Step 3 | Open recipe", underlined like a fact that can be pointed at.
    text("recipeBar", "GameFontHighlightSmall", 0):SetText(Style.Gray("||"))
    text("recipeText", "GameFontHighlightSmall", 0):SetText(LINK_COLOR .. "Open recipe|r")
    card.recipeText:SetPoint("TOPLEFT", card.recipeBar, "TOPRIGHT", 7, 0)
    card.recipe = factHover(card)
    card.recipe:SetPoint("TOPLEFT", card.recipeText, "TOPLEFT", 0, 0)
    card.recipe:SetScript("OnClick", function()
        openRecipe(card.view.recipe)
    end)
    card.skip = textButton(card, "Skip", function()
        if closes or not settling then
            skipStep(card.step)
        end
    end)
    card.skip:SetWidth(math.max(1, card.skip:GetTextWidth() or 0))
    -- "Done | Skip"
    card.split = card:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    card.split:SetText("||") -- one bar: the game reads a single one as a code's start
    card.split:SetPoint("RIGHT", card.skip, "LEFT", -BUTTON_GAP, 0)
    card.skip:SetFrameLevel(level + 3)
    card.act = textButton(card, "Done", function()
        local step = card.step
        if not step then
            return
        elseif step.status ~= "todo" then
            StepPanel.Undo(step.index)
        elseif closes then
            doNow(step)
        elseif not settling then
            markDone(step)
        end
    end)
    card.act:SetFrameLevel(level + 3)
    Style.Tooltip(card.act, function()
        return card.step.status ~= "todo" and "Undo" or closes and "Do now" or "Done"
    end, function()
        if card.step.status ~= "todo" then
            return "Reopen this step, marked " .. card.step.status .. " by mistake, and the steps that"
                .. " marking skipped or cut short."
        elseif closes then
            return "Make this the current step, before the ones above it. Right-click a step to mark it done."
        end
        return "Mark the current step as done. A buy marked done with nothing counted counts as fully bought."
    end)
    Style.Tooltip(card.skip, "Skip", "Skip this step and the steps that depend on it (posting what you"
        .. " skipped buying). A skipped buy stays out of new plans until newer data loads.")

    text("progress", lineFont, TEXT_WIDTH)
    card.facts, card.lines = {}, {} -- made as they are needed: factRow, bodyLine
    text("listTitle", lineFont, TEXT_WIDTH)
    card.listRows = {}
    text("listMore", "GameFontHighlightSmall", TEXT_WIDTH)
    card:Hide()
    return card
end

--- The yellow line under the current step while a replan would help: a click replans.
local function createNotice(f)
    local notice = CreateFrame("Button", nil, f)
    notice:SetWidth(TEXT_WIDTH)
    notice.label = notice:CreateFontString(nil, "OVERLAY", Compat.TrackerFonts())
    notice.label:SetPoint("TOPLEFT", notice, "TOPLEFT", 0, 0)
    notice.label:SetWidth(TEXT_WIDTH)
    notice.label:SetJustifyH("LEFT")
    notice.label:SetSpacing(3)
    notice:SetScript("OnClick", function()
        if not ns.PlansBuilding() then
            StepPanel.ReplanNow()
        end
    end)
    notice.reason = ""
    Style.Tooltip(notice, "Replan", function()
        return "Suggested: " .. notice.reason .. ". Click to rebuild the plan you follow."
    end)
    notice:Hide()
    return notice
end

--- Anchor the panel by its top-left corner where it now is, so it grows downward. Returns the
--- corner, or nil when the client doesn't say.
local function pinTop()
    local left, top = frame:GetLeft(), frame:GetTop()
    if left and top then
        frame:ClearAllPoints()
        frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    end
    return left, top
end

--- The header, the quest tracker's own ("All Objectives"): the plan and how far along it is over
--- the tracker's line, with its fold and filter buttons (the menu). It moves the panel; a click
--- opens the plan window.
local function createHeader(f)
    local _, headFont = Compat.TrackerFonts()
    local header = CreateFrame("Button", nil, f)
    header:SetSize(WIDTH, HEADER_HEIGHT)
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    local art = header:CreateTexture(nil, "BACKGROUND")
    art:SetPoint("CENTER", header, "CENTER", 0, 0)
    -- The art is 300 wide with 12 clear on each side, for the tracker's 260: widened to reach 8 past
    -- this panel's sides, as it does the tracker's, so the buttons sit inside its lines.
    art:SetAtlas("ui-questtracker-primary-objective-header")
    art:SetSize(WIDTH + 42, 40)
    header:RegisterForDrag("LeftButton")
    -- Dragging moves the panel only while it isn't docked; where you leave it is remembered.
    header:SetScript("OnDragStart", function()
        if not docked then
            f:StartMoving()
        end
    end)
    header:SetScript("OnDragStop", function()
        f:StopMovingOrSizing()
        f:SetUserPlaced(false) -- our saved position, not the client's layout cache
        if not docked then
            local left, top = pinTop()
            if left and top then
                ui().stepPos = { "TOPLEFT", "BOTTOMLEFT", left, top }
            end
        end
    end)
    header:SetScript("OnClick", openPlans)
    Style.Tooltip(header, StepPanel.Title, "Click: open or close the plan window. Drag to move the steps.")

    --- One of the header's small red buttons, with the tracker's art.
    local function redButton(right, onClick)
        local b = CreateFrame("Button", nil, header)
        b:SetSize(18, 19)
        b:SetPoint("RIGHT", header, "RIGHT", -right, 0)
        b:SetHighlightAtlas("ui-questtrackerbutton-red-highlight", "ADD")
        b:SetScript("OnClick", onClick)
        return b
    end
    f.fold = redButton(1, function()
        ui().stepFolded = not ui().stepFolded or nil
        render()
    end)
    Style.Tooltip(f.fold, function()
        return ui().stepFolded and "Show the steps" or "Fold the steps"
    end, "Folded, only this header stays.")
    f.menu = redButton(21, function(self)
        StepPanel.OpenMenu(self)
    end)
    f.menu:SetNormalAtlas("ui-questtrackerbutton-filter")
    f.menu:SetPushedAtlas("ui-questtrackerbutton-filter-pressed")
    Style.Tooltip(f.menu, "Menu", "Plans, undo the last step, scan the AH, replan, stop following.")

    f.title = header:CreateFontString(nil, "ARTWORK", headFont)
    f.title:SetPoint("LEFT", header, "LEFT", 7, 0)
    f.title:SetWidth(WIDTH - 7 - 44)
    f.title:SetJustifyH("LEFT")
    f.title:SetWordWrap(false)
    f.header = header
end

local function create()
    -- No mouse on the frame itself: clicks between its lines reach the world, as through the
    -- quest tracker. In the tracker's strata too, so windows open over it.
    local f = CreateFrame("Frame", "ForeverAHPlannerStep", UIParent)
    f:SetSize(WIDTH, PLACE_HEIGHT)
    f:SetMovable(true)
    f:SetFrameStrata("LOW")
    f:SetClampedToScreen(true) -- docked past the screen edge on a narrow or scaled UI

    -- The tracker's own background, see-through unless the Settings tab says otherwise. The
    -- NineSlice panel reads these two off its parent as it loads.
    f.layoutType, f.layoutTextureKit = "UniqueCornersLayout", "common-opacity-background"
    f.backdrop = CreateFrame("Frame", nil, f, "NineSlicePanelTemplate")
    -- The same margin around the header's lines on every side.
    f.backdrop:SetPoint("TOPLEFT", f, "TOPLEFT", -14, 6)
    f.backdrop:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 14, -6)
    f.backdrop:SetFrameLevel(f:GetFrameLevel())
    f.backdrop:SetAlpha(ns.GetOpacity("stepopacity") / 100)

    createHeader(f)
    -- The current step's card, the replan line, then the next steps' rows (nextRow), one of which
    -- may be open (the other card), and how many more there are.
    f.current = createCard(f, false)
    f.other = createCard(f, true)
    f.notice = createNotice(f)
    f.rows = {}
    f.more = textButton(f, "", function()
        local following = StepPanel.Following()
        ns.PlanWindow.Open(following and following.kind)
    end, "GameFontDisable")
    Style.Tooltip(f.more, "More steps", "Open the plan window, which lists them all. How many show here is in its"
        .. " Settings tab.")

    -- Blizzard's spinner (SharedXML SpinnerTemplate) over the current step while a Replan builds;
    -- a client without the template gets the text alone.
    local okSpin, spinner = pcall(CreateFrame, "Frame", nil, f, "SpinnerTemplate")
    if not okSpin then
        spinner = CreateFrame("Frame", nil, f)
    end
    spinner:SetSize(32, 32)
    spinner:SetPoint("CENTER", f.current, "CENTER", 0, 8)
    spinner:SetFrameLevel((f.current:GetFrameLevel() or 0) + 10)
    local spinText = spinner:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    spinText:SetPoint("TOP", spinner, "BOTTOM", 0, -2)
    spinText:SetText(Style.PLANNING)
    spinner:Hide()
    f.spinner = spinner
    f:Hide()
    return f
end

--- The Settings tab's step panel opacity, applied once the panel exists.
function StepPanel.ApplyOpacity()
    if frame then
        frame.backdrop:SetAlpha(ns.GetOpacity("stepopacity") / 100)
    end
end

--- The open window the panel sits beside, and the gap: the auction window or the bank, each if the
--- Settings tab says so. The bank's page tabs hang off its right side (Camelot/BankFrame.lua).
local function dockTarget()
    if ahOpen and ns.GetStepOption("snapah") then
        return Compat.AuctionHouseFrame(), 18
    elseif bankOpen and ns.GetStepOption("snapbank") then
        return Compat.BankFrame(), 18 + BANK_TABS
    end
end

--- Anchor the panel: to the right of the window it snaps to while that is open, else where you left it.
local function place()
    local window, gap = dockTarget()
    local err
    docked = false
    if window then
        docked, err = pcall(function()
            frame:ClearAllPoints()
            frame:SetPoint("TOPLEFT", window, "TOPRIGHT", gap, -6)
        end)
    end
    if not docked then
        frame:ClearAllPoints()
        -- Read with the height the panel had when it was fixed (positions saved before 21 Dec 2026
        -- may be by another corner), then held by its top.
        frame:SetHeight(PLACE_HEIGHT)
        local p = ui().stepPos
        if p then
            frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
        else
            frame:SetPoint("RIGHT", UIParent, "RIGHT", -60, 60)
        end
        pinTop()
    end
    debug(string.format("panel %s%s", docked and "docked" or "undocked",
        err and (" (dock failed: " .. tostring(err) .. ")") or (ahOpen and not window and " (nothing to dock to)" or "")))
end

--- Show the panel and place it.
local function showPanel()
    if not frame then
        local ok, made = pcall(create)
        if not ok then
            Compat.Print("The step panel failed to open (" .. tostring(made) .. "). /fahp step prints the step.")
            return false
        end
        frame = made
    end
    -- Show first: an error while placing or rendering must not leave the panel hidden (WoW
    -- hides Lua errors unless scriptErrors is on).
    frame:Show()
    place()
    local ok, renderErr = pcall(render)
    if not ok then
        Compat.Print("The step panel failed to draw: " .. tostring(renderErr))
    end
    return true
end

-- Combat, by its events: the game's own answer can lag behind them.
local inCombat = false
local autoHidden = false -- hidden for combat or an instance, to come back after

--- Hide the panel while you fight or in an instance (Settings tab), and bring it back after, unless
--- you had closed it. Opening it yourself meanwhile shows it.
local function autoHide()
    local away = (inCombat and ns.GetStepOption("hidecombat")) or (Compat.InInstance() and ns.GetStepOption("hideinstance"))
    if away and frame and frame:IsShown() then
        frame:Hide()
        autoHidden = true
    elseif not away and autoHidden then
        autoHidden = false
        if not ui().stepHidden then
            showPanel()
        end
    end
end

--- A Settings tab option of the panel changed (ns.SetStepOption).
function StepPanel.ApplyOptions()
    if frame and frame:IsShown() then
        place()
        render()
    end
    autoHide()
end

--- The plan being followed: { kind, title, finished, total }, or nil.
function StepPanel.Following()
    local run = currentRun()
    if not run then
        return nil
    end
    local finished, total = ns.Run.Counts(run)
    local current = currentStep()
    return { kind = run.kind, title = run.title, finished = finished, total = total, steps = run.steps,
        current = current and current.index, run = run }
end

local openedForScan = false -- the panel was closed and opened for a scan: close it after

--- A scan started (`active`) or ended (UI/Scanner.lua). It takes the panel over while
--- it runs, opening the panel if it was closed (and closing it again after, without changing
--- your choice to keep it closed); when it ends, the current step comes back as it was, and so
--- does the step open under it (the scan leaves `viewing` alone).
function StepPanel.ScanChanged(active)
    if active then
        if not (frame and frame:IsShown()) then
            openedForScan = showPanel()
            return
        end
    elseif openedForScan then
        openedForScan = false
        if frame then
            frame:Hide()
        end
        return
    end
    render()
end

--- Open the panel with step `index` of the followed plan open (a click in the plan window).
function StepPanel.ShowStep(index)
    ui().stepHidden, ui().stepFolded = false, nil
    viewing = index
    showPanel()
end

--- Remember what a run was built from, for the replan suggestion (Run.ReplanReason).
local function stamp(run)
    run.dataAt = ns.MarketDataAt()
    run.goldAt = Compat.PlayerMoney()
end

--- A trip step to the AH you're already at is done: finish it.
local function arriveIfHere()
    local step, run = currentStep()
    if ahOpen and step and step.type == "travel" and side == step.where then
        ns.Run.Complete(run, step)
        advanced()
    end
end

--- Follow `plan` (from Plans.BuildAll), replacing any plan being followed.
function StepPanel.Start(plan)
    local state = ns.CharState()
    state.run = ns.Run.New(plan, Compat.Now())
    stamp(state.run)
    announced = {}
    viewing, lastCurrent = nil, nil
    ns.Notice("Following " .. plan.title .. ". The step panel shows each step; it docks to the auction window.")
    advanced()
    arriveIfHere()
    if ns.PlanWindow then
        ns.PlanWindow.Render()
    end
    ui().stepHidden, ui().stepFolded = false, nil
    showPanel()
end

--- Replan pressed on the plan being followed: switch to the rebuilt `plan`, keeping the sell
--- steps for items you already hold (Run.Replan).
function StepPanel.Replan(plan)
    local state = ns.CharState()
    if not state.run then
        return
    end
    local run, carried = ns.Run.Replan(state.run, plan, Compat.Now())
    stamp(run)
    state.run = run
    viewing, lastCurrent, announced = nil, nil, {}
    ns.Notice(string.format("Plan updated: %d steps%s.", #run.steps,
        carried > 0 and string.format(", %d of them kept to sell what you already bought", carried) or ""))
    advanced()
    arriveIfHere()
    render()
end

--- Rebuild the plans from current gold and data, then switch the followed plan to its new
--- version (the plan window's Replan, from the panel).
function StepPanel.ReplanNow()
    local run = currentRun()
    if not run then
        return
    end
    -- Built a slice per frame (no freeze), with the panel's spinner meanwhile; the plan switches
    -- when they're in.
    local t0 = Compat.Clock()
    replanning = true
    ns.BuildPlansSliced(true, function(result, slices)
        replanning = false
        render() -- the spinner goes, whatever happens next
        debug(string.format("plans rebuilt in %d ms over %d frame%s", Compat.Clock() - t0, slices,
            slices == 1 and "" or "s"))
        if not result.plans then
            Compat.Print(result.error)
            return
        end
        if currentRun() ~= run then
            return -- stopped or replaced while the plans were building
        end
        if not result.plans[run.kind] then
            Compat.Print(run.kind == "level" and "This plan can't be replanned: run /fahp level again for a new leveling"
                .. " plan." or "This kind of plan was removed: open /fahp plans, pick Quickest or Deadline (each has Max"
                .. " risk) and Follow.")
            return
        end
        StepPanel.Replan(result.plans[run.kind])
        if ns.PlanWindow.IsShown() then
            ns.PlanWindow.Refresh() -- shows the plans just built
        end
    end)
    if replanning then
        render() -- still building: the spinner, until the callback above
    end
end

function StepPanel.Stop()
    local state = ns.CharState()
    if state.run then
        state.run = nil
        ns.Notice("Stopped following the plan.")
    end
    live, track, viewing, lastCurrent = {}, nil, nil, nil
    render()
    if ns.PlanWindow then
        ns.PlanWindow.Render()
    end
end

--- /fahp step: print the current step and toggle the panel.
function StepPanel.Toggle()
    local step = currentStep()
    if step then
        announce(step, true, true)
    else
        Compat.Print(table.concat(StepPanel.Lines(), ". "))
    end
    if frame and frame:IsShown() then
        frame:Hide()
        ui().stepHidden = true
    else
        ui().stepHidden = false
        showPanel()
    end
end

--- Open or close the panel without printing the step (the plan window's and minimap's icons).
function StepPanel.ToggleShown()
    if frame and frame:IsShown() then
        frame:Hide()
        ui().stepHidden = true
    else
        ui().stepHidden = false
        showPanel()
    end
end

--- At login: open unless you closed it last time. A cooldown the plan waited for that ended
--- while you were away is said in chat; one still running gets its reminder timer.
function StepPanel.OnLogin()
    if not ui().stepHidden then
        showPanel()
    end
    local step = currentStep()
    if step and step.type == "craft" and step.cooldown and step.readyAt then
        Compat.Print(string.format("|cff40e0d0Ready:|r %s is off cooldown. Step %d: %s", recipeText(step), step.index,
            StepPanel.Instruction(step)))
    end
    scheduleReminder()
end

function StepPanel.IsShown()
    return frame ~= nil and frame:IsShown()
end

local handlers = {}

function handlers.AUCTION_HOUSE_SHOW()
    ahOpen, warned, answered = true, false, sent
    side = Compat.AuctionHouseSide()
    debug("auction house side: " .. tostring(side))
    live = {}
    arriveIfHere()
    local step, run = currentStep()
    debug("following: " .. (step and ("step " .. step.index .. " (" .. step.type .. ")")
        or (run and "plan finished" or "no plan (press Follow in /fahp plans)")))
    -- Dock (unless you closed the panel). Without a plan it says how to start one.
    -- Blizzard_AuctionHouseUI loads on demand on this same event; dock once its frame exists.
    Compat.After(0, function()
        if ahOpen and not ui().stepHidden then
            showPanel()
        end
    end)
    if step then
        rebase(step)
        announce(step, true)
    end
    if ns.PlanWindow and ns.PlanWindow.IsShown() then
        ns.PlanWindow.Refresh() -- plans re-run on every AH open (spec, Re-validation)
    end
end

function handlers.AUCTION_HOUSE_CLOSED()
    recount()
    ahOpen, side, live, note = false, nil, {}, nil
    if frame and frame:IsShown() then
        place() -- undock, back to where you left it
        render()
    end
end

--- What the steps after trip `step` buy from a vendor, up to the next trip: { itemId, ... }.
local function tripItems(run, step)
    local items = {}
    for i = step.index + 1, #run.steps do
        local s = run.steps[i]
        if s.type == "travel" then
            break
        elseif s.type == "vendorbuy" or (s.type == "rank" and s.where == "vendor") then
            items[#items + 1] = s.itemId
        end
    end
    return items
end

local wrongVendorSaid = false -- once per merchant visit

--- Whether the open merchant is the one a vendor trip leads to: it sells an item the steps
--- after the trip buy there (11 Dec 2026, the user: another cooking vendor than the plan's
--- finished the trip to it). Nil while its goods haven't loaded (MERCHANT_UPDATE asks again);
--- a trip whose steps buy nothing here (or a merchant whose goods can't be read) counts any vendor.
local function rightVendor(run, step)
    local wanted = tripItems(run, step)
    if #wanted == 0 then
        return true
    end
    local sells = Compat.MerchantItems()
    if not sells then
        return true
    elseif not next(sells) then
        return nil
    end
    for _, id in ipairs(wanted) do
        if sells[id] then
            return true
        end
    end
    if not wrongVendorSaid then
        wrongVendorSaid = true
        ns.Notice(string.format("This vendor doesn't sell %s. The plan's is %s.", Style.ItemText(wanted[1], true),
            step.npc and (step.npc .. (step.place and (" in " .. step.place) or "")) or "another vendor"))
    end
    return false
end

--- A trip to a vendor, trainer or bank (location-aware planning, Part B) is done when you open
--- one of that kind there; a vendor trip, when it's the vendor that sells what comes next.
local function arriveAt(kind)
    local step, run = currentStep()
    if step and step.type == "travel" and step.detour and step.where == kind
        and (kind ~= "vendor" or rightVendor(run, step)) then
        ns.Run.Complete(run, step)
        advanced()
        -- advanced() doesn't redraw the panel (7 Dec 2026: the bank trip looked unfinished
        -- until a bag update redrew it).
        render()
    end
end

function handlers.MERCHANT_SHOW()
    merchantOpen, wrongVendorSaid = true, false
    arriveAt("vendor")
    rebase((currentStep()))
    render()
end

--- A merchant's goods can load after it opens: check the trip again then.
function handlers.MERCHANT_UPDATE()
    if merchantOpen then
        arriveAt("vendor")
    end
end

function handlers.TRAINER_SHOW()
    arriveAt("trainer")
end

function handlers.BANKFRAME_OPENED()
    bankOpen = true
    arriveAt("bank")
    Compat.After(0, function() -- once its window shows
        if bankOpen and frame and frame:IsShown() then
            place()
            render()
        end
    end)
end

function handlers.BANKFRAME_CLOSED()
    bankOpen = false
    if frame and frame:IsShown() then
        place()
        render()
    end
end

function handlers.PLAYER_REGEN_DISABLED()
    inCombat = true
    autoHide()
end

function handlers.PLAYER_REGEN_ENABLED()
    inCombat = false
    autoHide()
end

--- A loading screen ended: into or out of an instance, or a /reload mid-fight.
function handlers.PLAYER_ENTERING_WORLD()
    inCombat = Compat.InCombat()
    autoHide()
end

function handlers.MERCHANT_CLOSED()
    recount()
    merchantOpen = false
    render()
end

function handlers.COMMODITY_SEARCH_RESULTS_UPDATED(itemId)
    onResults(itemId, Compat.CommodityRows(itemId))
end

function handlers.ITEM_SEARCH_RESULTS_UPDATED(itemKey)
    if type(itemKey) ~= "table" then
        return
    end
    local rows, full = Compat.ItemRows(itemKey)
    local keys = {}
    for _, r in ipairs(rows) do
        r.key = ns.Live.KeyFromLink(r.link)
        if r.auctionId then
            auctions[r.auctionId] = { itemId = itemKey.itemID, qty = r.qty }
        end
        keys[#keys + 1] = tostring(r.key)
    end
    debug(string.format("item %s suffix %s: keys %s", tostring(itemKey.itemID), tostring(itemKey.itemSuffix),
        table.concat(keys, ", ")))
    if rows[1] and rows[1].link then
        debug("first link: " .. rows[1].link:gsub("|", "||")) -- escaped, so chat shows the raw fields
    end
    onResults(itemKey.itemID, rows, full)
end

handlers.BAG_UPDATE_DELAYED = recount

--- A purchase signal for the current buy step: `qty` units of `itemId`, or of the item named
--- `name` when the signal gives only a name. Purchases arrive by mail on Forever, so bags see
--- them only later; these count them as they happen. Several signals may report the same
--- purchase: each keeps its own count and the largest wins (see track).
local function purchased(source, itemId, qty, name)
    debug(string.format("%s: %s x%s", source, tostring(itemId or name), tostring(qty)))
    local step, run = currentStep()
    local function matches(s)
        return itemId == s.itemId or (name ~= nil and name == Compat.ItemName(s.itemId))
    end
    if step and not matches(step) then
        -- Bought another ready buy step's item (opened while browsing, say): that step becomes
        -- current and the purchase counts toward it.
        for _, s in ipairs(run.steps) do
            if s.type == "buy" and s.status == "todo" and (side == nil or s.where == side) and matches(s)
                and ns.Run.Blocker(run, s) == nil then
                ns.Run.Focus(run, s)
                advanced()
                step = s
                break
            end
        end
    end
    if not (step and step.type == "buy" and track and track.index == step.index and matches(step)) then
        return
    end
    track.sources[source] = (track.sources[source] or 0) + (qty or 1)
    recount()
end

--- A cast of a craft step's recipe counts one craft (units made in bags count too, if more).
--- Casting the recipe of another craft step makes that step current, even one still waiting
--- for its reagent buys.
function handlers.UNIT_SPELLCAST_SUCCEEDED(unit, _, spellId)
    if unit ~= "player" or not spellId then
        return
    end
    local step, run = currentStep()
    if not run then
        return
    end
    if not (step and step.type == "craft" and step.spellId == spellId) then
        -- Its craft step, ready or still waiting for reagent buys: you have the reagents, since
        -- the cast went through (3 Dec 2026: crafts cast while the step waited weren't counted).
        local other
        for _, s in ipairs(run.steps) do
            if s.type == "craft" and s.spellId == spellId and s.status == "todo" then
                other = s
                break
            end
        end
        if not other then
            return
        end
        ns.Run.Focus(run, other)
        advanced()
        step = other
    end
    if not (track and track.index == step.index) then
        rebase(step)
    end
    track.sources.cast = (track.sources.cast or 0) + 1
    debug(string.format("craft cast %d for step %d", track.sources.cast, step.index))
    recount()
    ns.Run.Cast(step, Compat.Now(), run) -- the next cast (this step's, or the next cast step) waits for the cooldown
    if step.status == "todo" and ns.Run.WaitLeft(step, Compat.Now()) then
        advanced() -- on to what's next while the cooldown runs
        render()
    end
end

--- Your skill list changed (a point gained): Level steps catch up. Detect reads the list on this
--- event too; read after it.
function handlers.SKILL_LINES_CHANGED()
    Compat.After(0, function()
        local run = currentRun()
        if not run then
            return
        end
        local done = StepPanel.SyncSkill(run, ns.CharState())
        for _, s in ipairs(done) do
            if s.type == "rank" then
                ns.Notice(string.format("Step %d done: %s can now reach %d.", s.index, Style.RankName(s), s.to))
            else
                ns.Notice(string.format("Step %d done: %s is at %d.", s.index, Style.ProfessionName(s.skillLine), s.to))
            end
        end
        if #done > 0 then
            advanced()
        end
        render()
    end)
end

--- A recipe learned: its Learn step is done (Detect records it among your known recipes).
function handlers.NEW_RECIPE_LEARNED(spellId)
    local run = currentRun()
    for _, s in ipairs(run and run.steps or {}) do
        if (s.type == "learn" or s.type == "train") and s.status == "todo" and s.spellId == spellId then
            s.done = 1
            ns.Run.Complete(run, s)
            ns.Notice(string.format("Step %d done: %s %s.", s.index, DONE_VERB[s.type],
                Style.RecipeName(s.spellId, s.type == "learn" and s.itemId or nil)))
            advanced()
            render()
            return
        end
    end
end

--- Commodity bought: the window's buy dialog holds the item and quantity it just confirmed.
function handlers.COMMODITY_PURCHASE_SUCCEEDED()
    local itemId, qty = Compat.CommodityPurchase()
    purchased("COMMODITY_PURCHASE_SUCCEEDED", itemId, qty)
end

--- The "You won an auction for X (xN)" chat message; names the item, not its id.
function handlers.AUCTION_HOUSE_SHOW_COMMODITY_WON_NOTIFICATION(name, qty)
    purchased("COMMODITY_WON", nil, qty, name)
end

function handlers.COMMODITY_PURCHASED(itemId, qty)
    purchased("COMMODITY_PURCHASED", itemId, qty)
end

--- Non-commodity bought: the auction's quantity comes from the listings read for it.
function handlers.AUCTION_HOUSE_PURCHASE_COMPLETED(auctionId)
    local a = auctions[auctionId]
    purchased("PURCHASE_COMPLETED", a and a.itemId, a and a.qty or 1)
end

function handlers.ITEM_PURCHASED(itemId)
    purchased("ITEM_PURCHASED", itemId, 1)
end

--- The item key info a click on the item's icon was waiting for has loaded: show it now.
function handlers.ITEM_KEY_ITEM_INFO_RECEIVED(itemId)
    local step = pendingShow
    if step and step.itemId == itemId and ahOpen then
        pendingShow = nil
        showInAH(step)
    end
end

function handlers.GET_ITEM_INFO_RECEIVED(itemId)
    local step = currentStep()
    if pendingLink and step and step.index == pendingLink and step.itemId == itemId then
        local link = Compat.ItemLink(itemId)
        if link then
            pendingLink = nil
            Compat.Print("Item: " .. link)
            render()
        end
    elseif step and step.itemId == itemId and frame and frame:IsShown() then
        render() -- its name in the headline becomes its link
    elseif frame and frame:IsShown() then
        for _, row in ipairs(frame.rows) do
            if row:IsShown() and row.step.itemId == itemId then
                renderSoon() -- "item N" becomes its name
                return
            end
        end
        if frame.other:IsShown() and frame.other.step.itemId == itemId then
            renderSoon()
        end
    end
end

--- A search the window sent that never gets an answer jams Forever's AH until the client
--- restarts (docs/spec.md, "AH queries"); say so instead of leaving you waiting.
function handlers.AUCTION_HOUSE_THROTTLED_MESSAGE_SENT()
    sent = sent + 1
    local mine = sent
    Compat.After(StepPanel.WATCHDOG_SECONDS, function()
        -- A full scan's request may never get the per-search answer this counts.
        if ahOpen and answered < mine and not warned
            and not ns.Scanner.Active(StepPanel.WATCHDOG_SECONDS + 5) then
            warned = true
            Compat.Print("|cffff5555The auction house hasn't answered a search for "
                .. StepPanel.WATCHDOG_SECONDS .. " s.|r If searches stay stuck, restart the game client"
                .. " (/reload doesn't clear it).")
        end
    end)
end

function handlers.AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED()
    answered = sent
end

-- Register each event on its own: the client raises an error for an event it doesn't know, and
-- one bad name must not leave the rest unregistered. /fahp debug lists any that failed.
local events = CreateFrame("Frame")
StepPanel.unregistered = {}
for event in pairs(handlers) do
    if not pcall(events.RegisterEvent, events, event) then
        StepPanel.unregistered[#StepPanel.unregistered + 1] = event
    end
end
events:SetScript("OnEvent", function(_, event, ...)
    handlers[event](...)
end)

return StepPanel
