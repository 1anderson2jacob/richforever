-- The step panel (phase 2b, "guide, don't drive"; docs/spec.md, Addon): follows one plan
-- step by step. Addon code cannot search, buy or post on Forever, so for each step the panel
-- prints the item as a chat link; you shift-click it, press the window's Search and click the
-- item; the panel reads the listings the window loaded, checks the step's stored assumption,
-- and tracks your buys (purchase signals) and posts (bag count).
-- The panel is a standing window: open from login until you close it, docked to the auction
-- window while that is open, elsewhere where you dragged it. ‹ › browse the plan's steps.

local _, ns = ...
local Compat = ns.Compat

local StepPanel = {}
ns.StepPanel = StepPanel

local WIDTH, HEIGHT = 350, 320
local BODY_WIDTH = WIDTH - 44 -- the message lines, left of the scroll bar
local LIST_TITLE_HEIGHT, LIST_ROW_HEIGHT = 16, 16
-- Under the headline (15 Dec 2026, as the plan window's figures): a darker card holding the
-- figures in columns split by thin rules, with the step's progress bar along its bottom; then
-- the amber bar shown while you browse another step; then the message area on its own darker
-- box, down to a rule over the buttons. render places them, as the card's height varies.
local CARD_TOP, CARD_FIGURES_HEIGHT, BAR_HEIGHT, CARD_PAD = 80, 36, 16, 6
local BROWSE_HEIGHT, GAP = 18, 6
local CARD_COLUMN = math.floor((WIDTH - 24) / 3)
local BODY_BOTTOM = 42 -- the message box ends this far above the panel's bottom, over the buttons' rule
local ICON_TRAVEL = "Interface\\Icons\\INV_Misc_Map_01"
local ICON_ADDON = "Interface\\Icons\\INV_Misc_Coin_02"
local ICON_COLLECT = "Interface\\Icons\\INV_Misc_Bag_08"
-- Where a step happens, under its headline, when it isn't an auction house.
local SUBS = { vendor = "Any vendor", vendorbuy = "A vendor that sells it", craft = "Your profession window",
    learn = "Your bags" }
StepPanel.WATCHDOG_SECONDS = 20

local Style = ns.Style
local money = Style.Money -- coin letters colored
local frame -- the panel, built on first use
local docked = false -- anchored to the auction window
local iconItemId -- the item whose icon the panel shows (its tooltip on hover), or nil
local viewing -- index of the step browsed with ‹ ›, or nil for the current step
local ahOpen, merchantOpen, side = false, false, nil
local live -- { index, check, deposit, mixed, full } from the last results for the current step
local note -- where an item you opened belongs, when its step can't be done here and now
-- Tracking of the current step: { index, base, doneBase, sources }. base is the bag count when
-- tracking began; sources counts units bought since then, per purchase signal. The signals are
-- kept apart and the largest counts, so one purchase reported by two of them isn't counted twice.
local track
local auctions = {} -- auctionID -> { itemId, qty } from the last item results read
local announced, pendingLink = {}, nil
local pendingShow -- item id to show in the AH once the client has its key info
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
    if step.type == "buy" or step.type == "post" then
        say("|cff9d9d9dAt the AH: click the item's icon on the step panel to see its listings"
            .. " (or shift-click the link above and press Search).|r")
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
    pendingShow = result == "pending" and step.itemId or nil
    if result == nil then
        Compat.Print("The auction window didn't take it. Shift-click the link and press Search instead.")
        announce(step, true, true)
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

--- The current step changed: new baseline, announce it, forget old live results.
advanced = function()
    local step, run = currentStep()
    live, note = nil, nil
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
        live = { index = step.index, check = check, mixed = mixed, full = full }
        -- Set the target from the first look only, before buying. After a purchase the window
        -- reloads the listings, sometimes before the purchase is counted and sometimes part-way,
        -- so later looks only report; the step ends at its target or when you press Done.
        if current and check.ok and step.done == 0 then
            ns.Run.Retarget(run, step, check.buyQty)
        end
    elseif step.type == "post" then
        local check = ns.Live.CheckPost(step, rows)
        live = { index = step.index, check = check, mixed = mixed, full = full,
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
            -- the panel switched steps). Its live check shows when you browse to it, and buying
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
    if not live or live.index ~= step.index then
        return { "|cff9d9d9dClick the item's icon to see its listings.|r" }
    end
    local c, lines = live.check, {}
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
        if live.deposit then
            lines[#lines + 1] = string.format("Deposit %s for %d h.", money(live.deposit), step.hours or 24)
        end
    end
    if live.mixed then
        lines[#lines + 1] = "|cff9d9d9d(Couldn't tell this item's variants apart; prices cover all of them.)|r"
    end
    if live.full == false then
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

--- The step the panel shows: the one browsed to with ‹ ›, else the current one. When nothing
--- is to be done now but a cooldown craft waits, that craft stands in for the current step
--- (Done and Skip act on it; its lines say when it's ready).
local function shownStep()
    local current, run = currentStep()
    if run and viewing and run.steps[viewing] then
        return run.steps[viewing], run, current
    end
    viewing = nil
    if run and not current then
        current = ns.Run.NextWait(run, Compat.Now())
    end
    return current, run, current
end

--- A step's state, for browsing: done, skipped, ready, waiting for an earlier step or for its
--- cooldown.
local function statusText(run, step)
    if step.status == "done" then
        return "|cff20ff20done|r"
    elseif step.status == "skipped" then
        return Style.Gray("skipped")
    end
    local blocker = ns.Run.Blocker(run, step)
    if blocker then
        return Style.Yellow("waiting for step " .. blocker.index)
    end
    local left = ns.Run.WaitLeft(step, Compat.Now())
    if left then
        return Style.Yellow("cooldown ready " .. inTime(left))
    end
    return "ready"
end

--- The message lines under the figures (where to go, the live check, notes, the replan
--- suggestion), and the step's item list, if it has one: { title, rows = { { itemId, text,
--- right } } }, drawn as rows like the plan window's (stripes, the item's tooltip on hover).
local function messageLines(run, step, current)
    local lines, list = {}, nil
    if step ~= current then
        if live and live.index == step.index then
            lines = liveLines(step) -- you opened this step's item while browsing it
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
            if step.teaches then
                lines[#lines + 1] = Style.Gray(Style.PaybackText(step))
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
            list.rows[#list.rows + 1] = { itemId = sg.itemId, text = string.format("%d-%d  %s", sg.from, sg.to,
                Style.RecipeName(sg.spellId, sg.itemId)), right = Style.Gray(sg.casts .. " casts") }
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
        if step.perDay then
            lines[#lines + 1] = Style.Gray(Style.PaybackText(step))
        end
    elseif step.type == "learn" then
        lines[#lines + 1] = Style.LearnHow(step)
        if step.perDay then
            lines[#lines + 1] = Style.Gray(Style.PaybackText(step))
        end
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
        local done = step.where == "bank" and "Done when you open the bank there (or press Done)."
            or step.where == "vendor" and "Done when you open a vendor's goods there (or press Done)."
            or step.where == "trainer" and "Done when you talk to the trainer there (or press Done)."
            or "Done when you open an auctioneer there (or press Done)."
        lines[#lines + 1] = Style.Gray(done)
    end
    if note then
        lines[#lines + 1] = Style.Yellow(note)
    end
    local reason = ns.Run.ReplanReason(run, ns.MarketDataAt(), Compat.PlayerMoney())
    if reason then
        lines[#lines + 1] = Style.Yellow("Replan suggested: " .. reason .. ". Menu > Replan.")
    end
    if list and #list.rows == 0 then
        list = nil
    end
    return lines, list
end

--- The step's key figures, as { label, value } (three at most).
local function figuresFor(step)
    local check = live and live.index == step.index and live.check
    if step.type == "buy" then
        return {
            { "MAX PRICE", money(step.price) },
            -- The plan's total (the headline says each); what the listings ask once you open them.
            check and check.ok and { "TOTAL (LIVE)", money(check.cost) }
                or { "TOTAL", step.avgBuy and money(step.avgBuy * step.qty) or "-" },
            -- Until you open its listings (the message lines say how).
            { "UNDER MAX", check and (check.available .. " listed") or "-" },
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
        return {
            { "CASTS", tostring(step.qty) },
            { "MAKES", tostring(math.floor(step.qty * (step.perCraft or 1))) },
            { "COOLDOWN", step.cooldown and Style.Hours(step.cooldown) or "none" },
        }
    elseif step.type == "collect" then
        return { { "ITEMS", tostring(step.qty) } }
    elseif step.type == "level" then
        local seg, chance, rank = levelNow(step)
        return {
            { "SKILL", string.format("%d / %d", rank, step.to) },
            { "CRAFT", seg and Style.RecipeName(seg.spellId, seg.itemId) or "-" },
            { "CHANCE", chance and string.format("%d%%", math.floor(chance * 100 + 0.5)) or "-" },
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
            { "PER DAY", step.perDay and money(step.perDay) or "-" },
            { "PAYS BACK", step.payback and string.format("%d days", math.ceil(step.payback)) or "-" },
        }
    elseif step.type == "learn" then
        return {
            { "SKILL", tostring(step.level or "-") },
            { "PER DAY", step.perDay and money(step.perDay) or "-" },
            { "PAYS BACK", step.payback and string.format("%d days", math.ceil(step.payback)) or "-" },
        }
    elseif step.type == "travel" and step.estimated and step.minutes then
        return { { "TRAVEL", step.minutes < 1 and "< 1 min" or string.format("%d min", math.floor(step.minutes + 0.5)) } }
    elseif step.type == "travel" and step.where == "neutral" then
        local minutes = ForeverAHPlannerDB.settings and ForeverAHPlannerDB.settings.travelMinutes
        return { { "ROUND TRIP", minutes and (minutes .. " min") or "-" } }
    end
    return {}
end

--- The plan's part of the view (StepPanel.View).
local function planView()
    local step, run, current = shownStep()
    if not run then
        return { icon = ICON_ADDON, head = "No plan being followed", sub = "", figures = {},
            body = { "Open /fahp plans, pick a plan and press Follow." } }
    end
    local finished, total = ns.Run.Counts(run)
    local plan = { finished = finished, total = total }
    local done = string.format("%d of %d steps done", finished, total)
    if not step then
        return { icon = ICON_ADDON, head = "Plan finished", sub = done, figures = {}, plan = plan,
            body = { Style.Yellow("Menu > Replan") .. " for a new one." } }
    end
    local body, list = messageLines(run, step, current)
    local view = { plan = plan, figures = figuresFor(step), body = body, list = list }
    if step.risk then
        -- Marked as the plan window marks a plan's main risk.
        view.body[#view.body + 1] = "|cffff8020!|r " .. Style.RiskLine(step.risk, step)
    end
    -- Browsing another step with < >: the bar under the figures says so (it used to be a gray line
    -- at the end of the messages, easy to miss) and takes you back on a click.
    if step ~= current then
        view.browsing = { back = current ~= nil, text = current
            and string.format("Viewing step %d. You're on step %d: click to go back.", step.index, current.index)
            or string.format("Viewing step %d. The plan is finished.", step.index) }
    end
    if step.type == "travel" then
        view.icon = ICON_TRAVEL
        view.head = Style.TravelText(step)
        view.sub = (step.where == "neutral" and not step.place) and "Booty Bay, Gadgetzan or Everlook" or ""
        if step.detour then
            view.sub = step.where == "trainer" and "Talk to the trainer when you're there"
                or step.where == "bank" and "Open the bank when you're there" or "Open the vendor when you're there"
        end
    elseif step.type == "collect" then
        view.icon = ICON_COLLECT
        view.head = string.format("%s %d item%s", Style.Action("collect"), step.qty, step.qty == 1 and "" or "s")
        view.sub = step.where == "bank" and ("Your bank" .. (step.place and (" in " .. step.place) or "")) or "Your mailbox"
    elseif step.type == "level" then
        local seg = levelNow(step)
        view.icon = seg and seg.itemId or ICON_ADDON
        view.head = string.format("%s %s to %d", Style.Action("level"), Style.ProfessionName(step.skillLine), step.to)
        view.sub = SUBS.craft
    elseif step.type == "rank" then
        local where = Style.RankWhere(step)
        view.icon = step.itemId or (step.items and step.items[1] and step.items[1].itemId) or ICON_ADDON
        view.head = Style.RankAction(step) .. " " .. Style.RankName(step)
        view.sub = step.where == "bags" and "Your bags" or where
            or ("Your " .. Style.ProfessionName(step.skillLine) .. " trainer")
    elseif step.type == "learn" or step.type == "train" then
        view.icon = step.itemId
        -- A link, like other steps' items, so a click puts it in chat or the box you're typing in
        -- (the AH's search): the recipe item to learn from, or a trainer's recipe spell.
        local link = step.type == "learn" and step.itemId and Compat.ItemLink(step.itemId)
            or step.type == "train" and step.spellId and Compat.SpellLink(step.spellId)
        view.head = Style.Action(step.type) .. " "
            .. (link or Style.RecipeName(step.spellId, step.type == "learn" and step.itemId or nil))
        view.sub = step.type == "learn" and SUBS.learn or Style.NpcPlace(step)
            or ("Your " .. Style.ProfessionName(step.skillLine) .. " trainer")
    else
        view.icon = step.itemId
        view.head = string.format("%s %d x %s", Style.Action(step.type), step.qty, Style.ItemText(step.itemId, true))
        view.sub = (step.type == "vendorbuy" and Style.NpcPlace(step)) or SUBS[step.type] or placeName(step.where)
    end
    view.sub = view.sub .. (view.sub ~= "" and "  |  " or "") .. (step ~= current and statusText(run, step) or done)
    if step.type == "level" then
        view.progress = { text = string.format("Skill %d of %d", step.from + step.done, step.to), done = step.done,
            total = step.qty, color = Style.ACTION_COLORS.level }
    elseif VERB[step.type] then
        view.progress = { text = string.format("%s %d of %d", VERB[step.type], step.done, step.qty),
            done = step.done, total = step.qty, color = Style.ACTION_COLORS[step.type] }
    end
    return view
end

-- A Replan from the panel is building plans (StepPanel.ReplanNow): the spinner shows over the
-- dimmed step and its buttons wait.
local replanning = false

local ICON_SCAN = "Interface\\Icons\\INV_Misc_Spyglass_03"
local SCAN_COLOR = "ff5bc0ff" -- the Buy blue

--- The scan in progress, which takes the panel over (the user, 6 Dec 2026): what it's doing, a
--- bar, and which step comes back when it ends. `p` is Scanner.Progress().
local function scanView(p)
    local step, run = shownStep()
    local v = { icon = ICON_SCAN, head = "Scanning the " .. p.label, sub = "Keep the auction window open",
        body = {} }
    if run then
        local finished, total = ns.Run.Counts(run)
        v.plan = { finished = finished, total = total }
    end
    v.figures = {
        { "AUCTIONS", p.n > 0 and tostring(p.n) or "-" },
        { "READ", p.n > 0 and string.format("%d%%", math.floor(100 * p.read / p.n)) or "-" },
        { "LOADING", p.state == "loading" and tostring(p.pending) or "-" },
    }
    if p.state == "throttle" then
        v.progress = { text = "Waiting for the auction house", done = 0, total = 1, color = SCAN_COLOR }
        v.body[1] = "The auction house is busy with other requests; the scan starts when it's free."
    elseif p.state == "requested" then
        v.progress = { text = "Waiting for the auction list", done = 0, total = 1, color = SCAN_COLOR }
        v.body[1] = "Asked for every auction here. The answer takes a few seconds (up to 90)."
    elseif p.state == "reading" then
        v.progress = { text = string.format("Read %d of %d", p.read, p.n), done = p.read, total = p.n,
            color = SCAN_COLOR }
        v.body[1] = "Reading the auctions."
    else
        v.progress = { text = string.format("Loading %d item%s", p.pending, p.pending == 1 and "" or "s"),
            done = math.max(0, p.n - p.pending), total = math.max(1, p.n), color = SCAN_COLOR }
        v.body[1] = "Loading item data the game hasn't seen yet for the last few auctions."
    end
    v.body[#v.body + 1] = Style.Gray(step and string.format("Step %d comes back when the scan is done.", step.index)
        or "The panel goes back to your plan when the scan is done.")
    return v
end

--- Everything the panel shows, as data (the frame only draws it; the tests read it too):
--- { icon (item id or texture path), head, sub, figures = { { label, value } },
---   progress = { text, done, total, color } or nil, plan = { finished, total } or nil, body = { lines },
---   browsing = { text, back } or nil (another step than the current one is shown),
---   list = { title, rows = { { itemId, text, right } } } or nil (an item list, drawn as rows) }.
--- A scan in progress shows instead of the step until it ends (scanView).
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
    if v.browsing then
        lines[#lines + 1] = v.browsing.text
    end
    if v.list then
        lines[#lines + 1] = v.list.title
        for _, r in ipairs(v.list.rows) do
            lines[#lines + 1] = r.text
        end
    end
    for _, l in ipairs(v.body) do
        lines[#lines + 1] = l
    end
    return lines
end

--- "ffrrggbb" -> r, g, b in 0..1.
local function rgb(hex)
    return tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255, tonumber(hex:sub(7, 8), 16) / 255
end

--- Row `i` of the panel's item list, made on first use: the plan window's look (a faint stripe
--- on every other row, a highlight on hover), the item's tooltip on hover, Shift-click links it.
local function listRow(i)
    local row = frame.listRows[i]
    if row then
        return row
    end
    row = CreateFrame("Button", nil, frame.content)
    row:SetSize(BODY_WIDTH, LIST_ROW_HEIGHT)
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    local stripe = row:CreateTexture(nil, "BACKGROUND")
    stripe:SetAllPoints()
    stripe:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0)
    row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.left:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.left:SetWidth(BODY_WIDTH - 90)
    row.left:SetJustifyH("LEFT")
    row.left:SetWordWrap(false)
    row.right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.right:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.right:SetWidth(84)
    row.right:SetJustifyH("RIGHT")
    row.right:SetWordWrap(false)
    row:SetScript("OnEnter", function(self)
        if self.itemId then
            Compat.ShowTooltip(self, self.itemId, {})
        end
    end)
    row:SetScript("OnLeave", Compat.HideTooltip)
    row:SetScript("OnClick", function(self)
        if self.itemId and Compat.ShiftDown() then
            Compat.InsertItemLink(self.itemId)
        end
    end)
    frame.listRows[i] = row
    return row
end

render = function()
    if not (frame and frame:IsShown()) then
        return
    end
    local v = StepPanel.View()
    local title = StepPanel.Title()
    if v.browsing then
        title = title:gsub("(Step %d+)", Style.Yellow("%1")) -- not the step you're on
    end
    frame.title:SetText(title)
    frame.planBar:SetMinMaxValues(0, math.max(1, v.plan and v.plan.total or 1))
    frame.planBar:SetValue(v.plan and v.plan.finished or 0)
    iconItemId = type(v.icon) == "number" and v.icon or nil
    frame.icon.tex:SetTexture(iconItemId and Compat.ItemIcon(v.icon) or v.icon)
    -- A headline too long for the large font takes the normal one before it's cut short (15 Dec
    -- 2026: "Buy 35 x [Wastewander Water Po..." lost the item's name).
    frame.head:SetFontObject("GameFontNormalLarge")
    frame.head:SetPoint("TOPLEFT", frame, "TOPLEFT", 58, -40)
    frame.head:SetText(v.head)
    if frame.head.GetStringWidth and (frame.head:GetStringWidth() or 0) > WIDTH - 72 then
        frame.head:SetFontObject("GameFontNormal")
        frame.head:SetPoint("TOPLEFT", frame, "TOPLEFT", 58, -43)
    end
    -- The headline's button covers its text, only when the step has something to link.
    local linkable = iconItemId or (shownStep() and shownStep().type == "train")
    frame.headButton:SetWidth(math.max(1, math.min(frame.head.GetStringWidth and frame.head:GetStringWidth() or 0,
        WIDTH - 72)))
    if linkable then
        frame.headButton:Show()
    else
        frame.headButton:Hide()
    end
    frame.sub:SetText(v.sub ~= "" and Style.Gray(v.sub) or "")
    for i, fig in ipairs(frame.figures) do
        fig.label:SetText(v.figures[i] and Style.Gray(v.figures[i][1]) or "")
        fig.value:SetText(v.figures[i] and v.figures[i][2] or "")
        if fig.rule then
            if v.figures[i] then
                fig.rule:Show()
            else
                fig.rule:Hide()
            end
        end
    end
    -- The card: the figures, the progress bar under them; hidden when it has neither.
    local hasFigures = #v.figures > 0
    local top = CARD_TOP
    if hasFigures or v.progress then
        local barTop = hasFigures and CARD_FIGURES_HEIGHT or CARD_PAD
        local height = v.progress and (barTop + BAR_HEIGHT + CARD_PAD) or CARD_FIGURES_HEIGHT
        frame.card:SetHeight(height)
        frame.card:Show()
        frame.bar:SetPoint("TOPLEFT", frame.card, "TOPLEFT", CARD_PAD, -barTop)
        frame.bar:SetPoint("TOPRIGHT", frame.card, "TOPRIGHT", -CARD_PAD, -barTop)
        top = top + height + GAP
    else
        frame.card:Hide()
    end
    if v.browsing then
        frame.browse:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -top)
        frame.browse:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -12, -top)
        frame.browse.label:SetText(v.browsing.text)
        frame.browse:SetEnabled(v.browsing.back and not replanning)
        frame.browse:Show()
        top = top + BROWSE_HEIGHT + GAP
    else
        frame.browse.label:SetText("")
        frame.browse:Hide()
    end
    frame.bodyBg:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -top)
    top = top + 4 -- the message lines' margin inside their box
    if v.progress then
        frame.bar:Show()
        frame.bar:SetMinMaxValues(0, math.max(1, v.progress.total))
        frame.bar:SetValue(math.min(v.progress.done, v.progress.total))
        frame.bar:SetStatusBarColor(rgb(v.progress.color))
        frame.bar.text:SetText(v.progress.text)
    else
        frame.bar:Hide()
        frame.bar.text:SetText("")
    end
    -- The item list first (title, then striped rows), then the message lines under it.
    local list, y = v.list, 0
    frame.listTitle:SetText(list and list.title or "")
    frame.listTitle:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -top)
    frame.scroll:ClearAllPoints()
    frame.scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -(top + (list and LIST_TITLE_HEIGHT or 0)))
    frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -30, BODY_BOTTOM + 4)
    local rows = list and list.rows or {}
    for i, entry in ipairs(rows) do
        local row = listRow(i)
        row.itemId = entry.itemId
        row.left:SetText(entry.text)
        row.right:SetText(entry.right or "")
        row:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -(y + (i - 1) * LIST_ROW_HEIGHT))
        row:Show()
    end
    for i = #rows + 1, #frame.listRows do
        frame.listRows[i]:Hide()
    end
    y = y + #rows * LIST_ROW_HEIGHT + (list and 6 or 0)
    frame.body:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
    frame.body:SetText(table.concat(v.body, "\n"))
    frame.content:SetHeight(math.max(1, y + frame.body:GetStringHeight() + 4))
    local step, run = shownStep()
    -- While a scan shows, the step's buttons are off: Done or Skip would act on a step you can't see.
    local scanning = ns.Scanner and ns.Scanner.Busy()
    local shownIndex = scanning and -1 or (step and step.index or 0)
    if frame.scrolledFor ~= shownIndex then
        frame.scrolledFor = shownIndex
        frame.scroll:SetVerticalScroll(0) -- a new step starts at the top
    end
    -- While a Replan builds, the step on show is about to be replaced: its buttons wait too.
    local busy = scanning or replanning
    local open = not busy and step ~= nil and step.status == "todo"
    -- A finished step shown (browsed back to): Done reads Undo and reopens it.
    local finished = not busy and step ~= nil and step.status ~= "todo"
    frame.done:SetText(finished and "Undo" or "Done")
    frame.done:SetEnabled(open or finished)
    frame.skip:SetEnabled(open)
    -- With the plan finished nothing is shown: < goes to its last step.
    frame.prev:SetEnabled(not busy and run ~= nil and (step == nil and #run.steps > 0 or step ~= nil and step.index > 1))
    frame.next:SetEnabled(not busy and run ~= nil and step ~= nil and step.index < #run.steps)
    if replanning then
        frame.spinner:Show()
        frame.content:SetAlpha(0.35)
    else
        frame.spinner:Hide()
        frame.content:SetAlpha(1)
    end
end

--- Redraw (e.g. after /fahp coins).
function StepPanel.Render()
    render()
end

--- The panel's title: the plan and the step shown, e.g. "Quickest gold - Step 4 of 36" ("...
--- - scanning" while a scan has the panel).
function StepPanel.Title()
    local step, run = shownStep()
    if ns.Scanner and ns.Scanner.Busy() then
        return (run and run.title or "Forever AH Planner") .. " - scanning"
    elseif not run then
        return "Forever AH Planner"
    elseif not step then
        return run.title .. " - finished"
    end
    return string.format("%s - Step %d of %d", run.title, step.index, #run.steps)
end

--- Browse to step `index` (nil: back to the current step).
local function view(index)
    local current = currentStep()
    viewing = index
    if current and index == current.index then
        viewing = nil
    end
    render()
end

--- Done / Skip on the step shown (browsed or current), then back to the current step.
local function act(fn)
    local step, run = shownStep()
    if step and step.status == "todo" then
        fn(run, step)
        viewing = nil
        advanced()
        render()
    end
end

--- Reopen step `index` of the plan you follow, marked done or skipped by mistake, with the steps
--- that marking skipped or capped (Run.Undo), then go to the current step. A skipped buy may be
--- planned again. Learn, Rank and Level steps the game shows done finish again at once.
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
    viewing = nil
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

--- The Menu button's entries, greyed out when they don't apply to the step shown.
function StepPanel.MenuItems()
    local step, run, current = shownStep()
    -- While a scan has the panel, the entries for the step it hides are off.
    local scanning = ns.Scanner and ns.Scanner.Busy()
    local browsing = not scanning and step ~= nil and step ~= current
    if scanning then
        step = nil
    end
    return {
        { text = current and ("Back to step " .. current.index) or "Back to the current step",
            enabled = browsing and current ~= nil, onClick = function()
                view(nil)
            end },
        { text = step and ("Do step " .. step.index .. " now") or "Do this step now",
            enabled = browsing and step.status == "todo", onClick = function()
                local blocker = ns.Run.Blocker(run, step)
                if blocker then
                    ns.Notice(string.format("Step %d was waiting for step %d; doing it now anyway.", step.index,
                        blocker.index))
                end
                ns.Run.Focus(run, step)
                viewing = nil
                advanced()
                render()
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
    }
end

function StepPanel.OpenMenu(owner)
    if not Compat.ContextMenu(owner, StepPanel.MenuItems()) then
        Compat.Print("Menus aren't available on this client: /fahp plans, /fahp step, /fahp stop.")
    end
end

local function button(f, label, width, point, x, y, onClick)
    local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetPoint(point, f, point, x, y)
    b:SetText(label)
    b:SetScript("OnClick", onClick)
    return b
end

local function create()
    local f = CreateFrame("Frame", "ForeverAHPlannerStep", UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(WIDTH, HEIGHT)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    -- Dragging moves the panel only while it isn't docked; where you leave it is remembered.
    f:SetScript("OnDragStart", function(self)
        if not docked then
            self:StartMoving()
        end
    end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        self:SetUserPlaced(false) -- our saved position, not the client's layout cache
        if not docked then
            local point, _, relPoint, x, y = self:GetPoint(1)
            if point then
                ui().stepPos = { point, relPoint, x, y }
            end
        end
    end)
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true) -- docked past the screen edge on a narrow or scaled UI
    if type(f.CloseButton) == "table" then
        f.CloseButton:HookScript("OnClick", function()
            ui().stepHidden = true -- stays closed until /fahp step or Follow
        end)
    end

    -- The plan window, as a small Plans button in the title bar's left corner.
    f.plansButton = Style.TitleButton(f, "Plans", "Open the plan window on the plan you follow.", openPlans)

    -- The title fills the bar between that button and the close button; a long plan name is cut short.
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 64, -5)
    title:SetPoint("TOPRIGHT", f, "TOPRIGHT", -30, -5)
    title:SetWordWrap(false)
    f.title = title

    local function bar(height)
        local b = CreateFrame("StatusBar", nil, f)
        b:SetHeight(height)
        b:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
        local bg = b:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0, 0, 0, 0.5)
        return b
    end

    -- The whole plan's progress, a thin gold bar under the title.
    f.planBar = bar(4)
    f.planBar:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -26)
    f.planBar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -26)
    f.planBar:SetStatusBarColor(1, 0.82, 0)

    -- The item's icon (its tooltip on hover), the step in large type, and where it happens.
    local icon = CreateFrame("Button", nil, f)
    icon:SetSize(36, 36)
    icon:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -38)
    icon.tex = icon:CreateTexture(nil, "ARTWORK")
    icon.tex:SetAllPoints()
    icon:SetScript("OnEnter", function(self)
        if iconItemId then
            -- The item's own tooltip, then what a click does.
            Compat.ShowTooltip(self, iconItemId, { Style.Gray(ahOpen and "Click: show its listings in the auction window."
                or "At the AH, click to show its listings.") })
        else
            Compat.ShowTooltip(self, nil, { StepPanel.Title(), StepPanel.View().head }) -- a trip, or no plan
        end
    end)
    icon:SetScript("OnLeave", Compat.HideTooltip)
    icon:SetScript("OnClick", function()
        local step = shownStep()
        -- Shift-click links the item, as on an item in your bags (11 Dec 2026, the user: shift-
        -- clicking the recipe's icon never linked it; the icon only showed its listings).
        if Compat.ShiftDown() then
            linkStep(step)
            return
        end
        showInAH(step)
    end)
    f.icon = icon

    local head = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    head:SetPoint("TOPLEFT", f, "TOPLEFT", 58, -40)
    head:SetWidth(WIDTH - 72)
    head:SetJustifyH("LEFT")
    head:SetWordWrap(false)
    f.head = head
    -- A button over the headline (sized to its text in render): a click, Shift or not, links the
    -- step's item; hovering shows the item. The headline's own hyperlink (below) never got its
    -- clicks in game (11 Dec 2026, the user: shift-clicking [Recipe: Elixir of Minor Agility] in
    -- the title never linked it, the icon did), likely as the panel takes the mouse for dragging.
    local headButton = CreateFrame("Button", nil, f)
    headButton:SetPoint("TOPLEFT", head, "TOPLEFT", 0, 2)
    headButton:SetSize(WIDTH - 72, 20)
    headButton:SetScript("OnClick", function()
        linkStep((shownStep()))
    end)
    headButton:SetScript("OnEnter", function(self)
        if iconItemId then
            Compat.ShowTooltip(self, iconItemId, { Style.Gray("Click: link it (chat, the box you're typing in,"
                .. " or the AH's search).") })
        else
            Compat.ShowTooltip(self, nil, { StepPanel.Title(), Style.Gray("Click: link its recipe in chat.") })
        end
    end)
    headButton:SetScript("OnLeave", Compat.HideTooltip)
    f.headButton = headButton
    -- The item name in the headline is its link: click it to put the link where a shift-click
    -- would (the chat box you're typing in, a search box), as with items in your bags.
    if f.SetHyperlinksEnabled then
        f:SetHyperlinksEnabled(true)
    end
    f:SetScript("OnHyperlinkClick", function(_, _, text)
        Compat.InsertLink(text)
    end)
    f:SetScript("OnHyperlinkEnter", function(self, link)
        Compat.ShowLinkTooltip(self, link, { Style.Gray("Click: put the link in chat, or in the box you're typing in.") })
    end)
    f:SetScript("OnHyperlinkLeave", Compat.HideTooltip)

    local sub = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sub:SetPoint("TOPLEFT", f, "TOPLEFT", 58, -62)
    sub:SetWidth(WIDTH - 72)
    sub:SetJustifyH("LEFT")
    sub:SetWordWrap(false)
    f.sub = sub

    -- The card (render sizes it): up to three figures, small gray label over the value, in
    -- columns split by thin rules, and the step's progress bar along its bottom.
    local card = CreateFrame("Frame", nil, f)
    card:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -CARD_TOP)
    card:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -CARD_TOP)
    card:SetHeight(CARD_FIGURES_HEIGHT)
    local cardBg = card:CreateTexture(nil, "BACKGROUND")
    cardBg:SetAllPoints()
    cardBg:SetColorTexture(0, 0, 0, 0.3)
    for _, edge in ipairs({ "TOP", "BOTTOM" }) do
        local line = card:CreateTexture(nil, "BORDER")
        line:SetHeight(1)
        line:SetPoint(edge .. "LEFT", card, edge .. "LEFT", 0, 0)
        line:SetPoint(edge .. "RIGHT", card, edge .. "RIGHT", 0, 0)
        line:SetColorTexture(1, 1, 1, 0.1)
    end
    f.card = card
    f.figures = {}
    for i = 1, 3 do
        local left = (i - 1) * CARD_COLUMN
        local label = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("TOPLEFT", card, "TOPLEFT", left + CARD_PAD, -CARD_PAD)
        local value = card:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        value:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -2)
        value:SetWidth(CARD_COLUMN - 2 * CARD_PAD)
        value:SetJustifyH("LEFT")
        value:SetWordWrap(false)
        local rule
        if i > 1 then
            rule = card:CreateTexture(nil, "BORDER")
            rule:SetSize(1, CARD_FIGURES_HEIGHT - 2 * CARD_PAD)
            rule:SetPoint("TOPLEFT", card, "TOPLEFT", left, -CARD_PAD)
            rule:SetColorTexture(1, 1, 1, 0.12)
        end
        f.figures[i] = { label = label, value = value, rule = rule }
    end

    -- The step's progress, in the action's color (render places it in the card).
    f.bar = bar(BAR_HEIGHT)
    f.bar:SetFrameLevel((card:GetFrameLevel() or 0) + 1)
    f.bar.text = f.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.bar.text:SetPoint("CENTER", f.bar, "CENTER", 0, 0)

    -- While you browse another step: an amber bar that takes you back to yours on a click.
    local browse = CreateFrame("Button", nil, f)
    browse:SetHeight(BROWSE_HEIGHT)
    local browseBg = browse:CreateTexture(nil, "BACKGROUND")
    browseBg:SetAllPoints()
    browseBg:SetColorTexture(1, 0.82, 0, 0.16)
    local browseEdge = browse:CreateTexture(nil, "BORDER")
    browseEdge:SetPoint("TOPLEFT", browse, "TOPLEFT", 0, 0)
    browseEdge:SetPoint("BOTTOMLEFT", browse, "BOTTOMLEFT", 0, 0)
    browseEdge:SetWidth(2)
    browseEdge:SetColorTexture(1, 0.82, 0, 0.9)
    browse:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    browse.label = browse:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    browse.label:SetPoint("LEFT", browse, "LEFT", 8, 0)
    browse.label:SetPoint("RIGHT", browse, "RIGHT", -6, 0)
    browse.label:SetJustifyH("LEFT")
    browse.label:SetWordWrap(false)
    browse:SetScript("OnClick", function()
        view(nil)
    end)
    Style.Tooltip(browse, function()
        local _, _, current = shownStep()
        return current and ("Back to step " .. current.index) or "Plan finished"
    end, "You're looking at another step of the plan (< >). Click to go back to the one you're on.")
    browse:Hide()
    f.browse = browse

    -- The message area's darker box (render moves its top), then a rule over the buttons.
    local bodyBg = f:CreateTexture(nil, "BACKGROUND", nil, 7)
    bodyBg:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, BODY_BOTTOM)
    bodyBg:SetColorTexture(0, 0, 0, 0.3)
    f.bodyBg = bodyBg
    local buttonsRule = f:CreateTexture(nil, "ARTWORK")
    buttonsRule:SetHeight(1)
    buttonsRule:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, BODY_BOTTOM - 4)
    buttonsRule:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, BODY_BOTTOM - 4)
    buttonsRule:SetColorTexture(1, 1, 1, 0.15)

    -- The message lines scroll when they don't fit (a long Get list, 3 Dec 2026). The scroll bar
    -- sits in the right margin and hides while everything fits.
    local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -CARD_TOP)
    scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -30, BODY_BOTTOM + 4)
    -- Blizzard's ScrollFrame_OnScrollRangeChanged hides the bar while nothing scrolls when this is
    -- set (Blizzard_SharedXML/SecureScrollTemplates.lua); the template's OnLoad already ran and
    -- showed it, so start it hidden, as Blizzard's own input scroll frames do.
    scroll.scrollBarHideable = true
    if type(scroll.ScrollBar) == "table" then
        scroll.ScrollBar:Hide()
    end
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(BODY_WIDTH, 1)
    scroll:SetScrollChild(content)
    -- An item list's title stays put above the scrolling part (render moves the scroll frame
    -- down under it); its rows (listRow) scroll, above the message lines.
    f.listTitle = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.listTitle:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -CARD_TOP)
    f.listTitle:SetWidth(BODY_WIDTH)
    f.listTitle:SetJustifyH("LEFT")
    f.listRows = {}
    local body = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    body:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
    body:SetWidth(BODY_WIDTH)
    body:SetJustifyH("LEFT")
    body:SetJustifyV("TOP")
    body:SetSpacing(3)
    f.scroll, f.content, f.body = scroll, content, body

    -- Blizzard's spinner (SharedXML SpinnerTemplate) over the message area while a Replan builds;
    -- a client without the template gets the text alone.
    local okSpin, spinner = pcall(CreateFrame, "Frame", nil, f, "SpinnerTemplate")
    if not okSpin then
        spinner = CreateFrame("Frame", nil, f)
    end
    spinner:SetSize(44, 44)
    spinner:SetPoint("CENTER", scroll, "CENTER", 0, 10)
    spinner:SetFrameLevel((scroll:GetFrameLevel() or 0) + 10)
    local spinText = spinner:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    spinText:SetPoint("TOP", spinner, "BOTTOM", 0, -4)
    spinText:SetText(Style.PLANNING)
    spinner:Hide()
    f.spinner = spinner

    -- One row: browse, the two per-step actions, and a menu for the rest.
    f.prev = button(f, "<", 30, "BOTTOMLEFT", 12, 10, function()
        local step, run = shownStep()
        if step then
            view(step.index - 1)
        elseif run and #run.steps > 0 then
            view(#run.steps) -- the plan is finished: its last step
        end
    end)
    f.next = button(f, ">", 30, "BOTTOMLEFT", 44, 10, function()
        local step = shownStep()
        if step then
            view(step.index + 1)
        end
    end)
    -- Three groups, a little apart: browse, the step's two actions (Done a little wider), the menu.
    f.done = button(f, "Done", 78, "BOTTOMLEFT", 88, 10, function()
        local shown = shownStep()
        if shown and shown.status ~= "todo" then
            StepPanel.Undo(shown.index)
            return
        end
        act(function(run, step)
            ns.Run.Complete(run, step, true)
        end)
    end)
    f.skip = button(f, "Skip", 74, "BOTTOMLEFT", 170, 10, function()
        act(function(run, step)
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
    end)
    f.menu = button(f, "Menu", 74, "BOTTOMRIGHT", -12, 10, function(self)
        StepPanel.OpenMenu(self)
    end)
    Style.Tooltip(f.done, function()
        local step = shownStep()
        return step and step.status ~= "todo" and "Undo" or "Done"
    end, function()
        local step = shownStep()
        if step and step.status ~= "todo" then
            return "Reopen the step shown, marked " .. step.status .. " by mistake, and the steps that"
                .. " marking skipped or cut short."
        end
        return "Mark the step shown as done. A buy marked done with nothing counted counts as fully bought."
    end)
    Style.Tooltip(f.skip, "Skip", "Skip the step shown and the steps that depend on it (posting what you"
        .. " skipped buying). A skipped buy stays out of new plans until newer data loads.")
    Style.PlainBackground(f)
    Style.MetalBorder(f)
    Style.SetBackgroundOpacity(f, ns.GetOpacity("stepopacity"))
    f:Hide()
    return f
end

--- The Settings tab's step panel opacity, applied once the panel exists.
function StepPanel.ApplyOpacity()
    if frame then
        Style.SetBackgroundOpacity(frame, ns.GetOpacity("stepopacity"))
    end
end

--- Anchor the panel: to the auction window's right while it is open, else where you left it.
local function place()
    local ah = Compat.AuctionHouseFrame()
    local err
    docked = false
    if ahOpen and ah then
        docked, err = pcall(function()
            frame:ClearAllPoints()
            frame:SetPoint("TOPLEFT", ah, "TOPRIGHT", 4, 0)
        end)
    end
    if not docked then
        frame:ClearAllPoints()
        local p = ui().stepPos
        if p then
            frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
        else
            frame:SetPoint("RIGHT", UIParent, "RIGHT", -60, 60)
        end
    end
    debug(string.format("panel %s%s", docked and "docked to the AH" or "undocked",
        err and (" (dock failed: " .. tostring(err) .. ")") or (ahOpen and not ah and " (no AuctionHouseFrame)" or "")))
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
--- your choice to keep it closed); when it ends, the step shown before comes back as it was
--- (browsing included: the scan leaves `viewing` alone).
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

--- Open the panel on step `index` of the followed plan (a click in the plan window).
function StepPanel.ShowStep(index)
    ui().stepHidden = false
    showPanel()
    view(index)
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
    viewing = nil
    ns.Notice("Following " .. plan.title .. ". The step panel shows each step; it docks to the auction window.")
    advanced()
    arriveIfHere()
    if ns.PlanWindow then
        ns.PlanWindow.Render()
    end
    ui().stepHidden = false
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
    viewing, announced = nil, {}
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
    live, track, viewing = nil, nil, nil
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
    live = nil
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
    ahOpen, side, live, note = false, nil, nil, nil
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
    arriveAt("bank")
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
                viewing = nil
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
        viewing = nil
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
            viewing = nil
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
    if pendingShow and pendingShow == itemId and ahOpen then
        pendingShow = nil
        local step = shownStep()
        if step and step.itemId == itemId then
            showInAH(step)
        end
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
