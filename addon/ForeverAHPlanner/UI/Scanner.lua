-- Full AH scan (/fahp scan, or the step panel's Menu): asks the open auction house for every
-- auction (C_AuctionHouse.ReplicateItems, the call Auctionator's scan uses), reads them in
-- batches, keys them like the collector, and saves the per-item figures for that house
-- (Planner/Scan.lua). Plans then price with the scan until a newer data file arrives.
-- WoW calls go through Compat; this file owns the event frame. docs/spec.md, "AH scan".

local _, ns = ...
local Compat = ns.Compat

local Scanner = {}
ns.Scanner = Scanner

Scanner.TIMEOUT = 90 -- seconds to wait for the AH to answer
Scanner.BATCH = 500 -- auctions read per frame
Scanner.LOAD_WAIT = 15 -- seconds to wait for item data the client doesn't have yet
Scanner.LOAD_POLL = 0.5

local ahOpen, side = false, nil
-- The scan in progress: { house, label, state ("throttle" | "requested" | "reading" |
-- "loading"), n, read, auctions, pending (indexes waiting for item data), requested
-- (item ids asked for), dropped }, or nil.
local job
local endedAt = 0 -- when the last scan ended (the step panel's search watchdog stays quiet)

local events = CreateFrame("Frame")

local function db()
    ForeverAHPlannerDB.scans = ForeverAHPlannerDB.scans or {}
    return ForeverAHPlannerDB.scans
end

function Scanner.Busy()
    return job ~= nil
end

--- A scan is running or ended within `seconds`.
function Scanner.Active(seconds)
    return job ~= nil or Compat.Now() - endedAt <= (seconds or 0)
end

--- Seconds until the AH takes another full scan (0 = now).
function Scanner.Wait()
    local last = ForeverAHPlannerDB and ForeverAHPlannerDB.scanAt or 0
    return math.max(0, last + ns.Scan.MIN_INTERVAL - Compat.Now())
end

--- One line on the scan in progress, for the step panel, or nil.
function Scanner.Status()
    if not job then
        return nil
    end
    if job.state == "throttle" then
        return "Scanning " .. job.label .. ": waiting for the auction house..."
    elseif job.state == "requested" then
        return "Scanning " .. job.label .. ": waiting for the auction list..."
    elseif job.state == "reading" then
        return string.format("Scanning %s: %d%%", job.label, math.floor(100 * job.read / math.max(1, job.n)))
    end
    return string.format("Scanning %s: loading %d items...", job.label, #job.pending)
end

--- The scan in progress, for the step panel (which it takes over while it runs): { label, state
--- ("throttle" | "requested" | "reading" | "loading"), n (auctions listed, 0 until answered),
--- read, found (auctions kept so far), pending (waiting for item data) }, or nil.
function Scanner.Progress()
    if not job then
        return nil
    end
    return { label = job.label, state = job.state, n = job.n, read = job.read, found = #job.auctions,
        pending = #job.pending }
end

local function refresh()
    if ns.StepPanel then
        ns.StepPanel.Render()
    end
end

local function stop(message)
    job = nil
    endedAt = Compat.Now()
    events:UnregisterEvent("REPLICATE_ITEM_LIST_UPDATE")
    events:UnregisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
    if message then
        Compat.Print(message)
    end
    if ns.StepPanel then
        ns.StepPanel.ScanChanged(false) -- back to the step that was shown
    end
end

local function add(a)
    local key = ns.Scan.KeyFromLink(a.link, a.itemId)
    if key then
        job.auctions[#job.auctions + 1] = { key = key, unit = ns.Scan.UnitPrice(a.buyout, a.qty), qty = a.qty }
    else
        job.dropped = job.dropped + 1
    end
end

local function complete()
    local items, count = ns.Scan.Aggregate(job.auctions)
    db()[job.house] = { at = Compat.Now(), auctions = #job.auctions, items = count, data = ns.Scan.Encode(items) }
    local skipped = job.dropped > 0 and string.format(" (%d unreadable, left out)", job.dropped) or ""
    stop(string.format("Scanned the %s: %d auctions of %d items%s. Plans use these prices now%s.", job.label,
        #job.auctions, count, skipped, ns.StepPanel and ns.StepPanel.Following() and "; Menu > Replan to update yours"
        or ""))
    if ns.PlanWindow and ns.PlanWindow.IsShown() then
        ns.PlanWindow.Refresh()
    end
end

--- Re-read auctions whose item data was missing, until all are in or LOAD_WAIT runs out.
local function loadPending(started)
    if not job then
        return
    end
    local still = {}
    for _, i in ipairs(job.pending) do
        local a = Compat.ReplicateAuction(i)
        if a and a.ready and a.link then
            add(a)
        elseif a then
            still[#still + 1] = i
        end
    end
    job.pending = still
    if #still == 0 or Compat.Now() - started >= Scanner.LOAD_WAIT then
        job.dropped = job.dropped + #still
        complete()
        return
    end
    refresh()
    local mine = job
    Compat.After(Scanner.LOAD_POLL, function()
        if job == mine then
            loadPending(started)
        end
    end)
end

local function readFrom(start)
    if not job then
        return
    end
    local last = math.min(start + Scanner.BATCH, job.n) - 1
    for i = start, last do
        local a = Compat.ReplicateAuction(i)
        if a then
            if a.ready and a.link then
                add(a)
            elseif Compat.ItemExists(a.itemId) then
                job.pending[#job.pending + 1] = i
                if not job.requested[a.itemId] then
                    job.requested[a.itemId] = true
                    Compat.RequestItem(a.itemId)
                end
            else
                job.dropped = job.dropped + 1
            end
        end
    end
    job.read = last + 1
    if job.read < job.n then
        refresh()
        local mine = job
        Compat.After(0, function()
            if job == mine then
                readFrom(mine.read)
            end
        end)
    else
        job.state = "loading"
        loadPending(Compat.Now())
    end
end

local function send()
    job.state = "requested"
    events:UnregisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
    events:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
    if not Compat.ReplicateItems() then
        stop("This client has no full-scan call (C_AuctionHouse.ReplicateItems).")
        return
    end
    -- The AH's limit counts the request, answered or not.
    ForeverAHPlannerDB.scanAt = Compat.Now()
    Compat.Print("Scanning the " .. job.label .. ". Keep the auction window open until it says done.")
    refresh()
    local mine = job
    Compat.After(Scanner.TIMEOUT, function()
        if job == mine and job.state == "requested" then
            stop("|cffff5555The auction house didn't answer the scan in " .. Scanner.TIMEOUT .. " s.|r If another"
                .. " addon (Auctionator) ran a full scan in the last 15 minutes, try again after that.")
        end
    end)
end

--- Start a full scan of the open auction house.
function Scanner.Start()
    if job then
        Compat.Print(Scanner.Status())
        return
    end
    if not ahOpen then
        Compat.Print("Open an auction house first (talk to an auctioneer), then scan.")
        return
    end
    local house, label = ns.ScanHouse(side)
    if not house then
        Compat.Print(label)
        return
    end
    local wait = Scanner.Wait()
    if wait > 0 then
        Compat.Print(string.format("The auction house allows one full scan per 15 minutes: next in %d:%02d.",
            math.floor(wait / 60), wait % 60))
        return
    end
    job = { house = house, label = label, state = "throttle", n = 0, read = 0, auctions = {}, pending = {},
        requested = {}, dropped = 0 }
    if ns.StepPanel then
        ns.StepPanel.ScanChanged(true) -- the scan takes the panel over until it ends
    end
    if Compat.AHThrottleReady() then
        send()
    else
        events:RegisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
        refresh()
    end
end

local handlers = {}

function handlers.AUCTION_HOUSE_SHOW()
    ahOpen, side = true, Compat.AuctionHouseSide()
end

function handlers.AUCTION_HOUSE_CLOSED()
    ahOpen, side = false, nil
    if job then
        stop("Scan stopped: the auction window closed. The AH counts it, so the next scan is in 15 minutes.")
    end
end

function handlers.AUCTION_HOUSE_THROTTLED_SYSTEM_READY()
    if job and job.state == "throttle" then
        send()
    end
end

function handlers.REPLICATE_ITEM_LIST_UPDATE()
    if not (job and job.state == "requested") then
        return
    end
    events:UnregisterEvent("REPLICATE_ITEM_LIST_UPDATE")
    job.state = "reading"
    job.n = Compat.NumReplicateItems()
    if ns.debug then
        Compat.Print("|cff9d9d9ddebug:|r scan answered: " .. job.n .. " auctions")
    end
    readFrom(0)
end

events:RegisterEvent("AUCTION_HOUSE_SHOW")
events:RegisterEvent("AUCTION_HOUSE_CLOSED")
events:SetScript("OnEvent", function(_, event, ...)
    handlers[event](...)
end)

return Scanner
