-- Tests for Planner/Live.lua (live checks against loaded listings) and Planner/Run.lua
-- (following a plan step by step).

return function(t)
    local function row(unit, qty, extra)
        local r = { unit = unit, qty = qty }
        for k, v in pairs(extra or {}) do
            r[k] = v
        end
        return r
    end

    t.it("reads item keys from links, bonus ids sorted", function()
        local ns = t.fresh()
        local K = ns.Live.KeyFromLink
        t.eq(K("|cffffffff|Hitem:3575::::::::70:::::::::|h[Iron Bar]|h|r"), "3575")
        t.eq(K("|cff1eff00|Hitem:15226::::::::60::::2:6654:1:::::|h[Green]|h|r"), "15226:1.6654")
        t.eq(K("item:19019:0:0:0:0:0:0:0:60:0:0:0:1:6654"), "19019:6654")
        t.eq(K("not a link"), nil)
        t.eq(K(nil), nil)
    end)

    t.it("picks rows for the step's variant, or all of them when none match", function()
        local ns = t.fresh()
        local rows = { row(100, 1, { key = "15226:6654" }), row(90, 1, { key = "15226:6655" }) }
        local exact, mixed = ns.Live.ForKey(rows, "15226:6654")
        t.eq(#exact, 1)
        t.eq(mixed, false)
        local all
        all, mixed = ns.Live.ForKey(rows, "15226:1")
        t.eq(#all, 2)
        t.eq(mixed, true)
        all, mixed = ns.Live.ForKey({ row(5, 1) }, "3575") -- commodity rows carry no key
        t.eq(#all, 1)
        t.eq(mixed, false)
    end)

    t.it("checks a buy against the cheapest listings, skipping your own", function()
        local ns = t.fresh()
        local step = { price = 300, qty = 20 }
        local rows = { row(320, 50), row(250, 8), row(200, 5), row(150, 30, { own = true }) }
        local c = ns.Live.CheckBuy(step, rows)
        t.eq({ c.lowest, c.available, c.buyQty, c.cost, c.ok, c.short }, { 200, 13, 13, 5 * 200 + 8 * 250, true, true })
        c = ns.Live.CheckBuy({ price = 300, qty = 10 }, rows)
        t.eq({ c.buyQty, c.cost, c.short }, { 10, 5 * 200 + 5 * 250, false })
        t.eq(c.avg, 225)
        c = ns.Live.CheckBuy({ price = 150, qty = 10 }, rows)
        t.eq({ c.ok, c.lowest, c.buyQty }, { false, 200, 0 })
    end)

    t.it("buys whole auctions only for non-commodities", function()
        local ns = t.fresh()
        local rows = { row(100, 5, { whole = true }), row(110, 1, { whole = true }) }
        local c = ns.Live.CheckBuy({ price = 200, qty = 3 }, rows)
        t.eq({ c.buyQty, c.cost }, { 1, 110 }) -- the 5-stack is more than wanted
    end)

    t.it("prices a post one copper under the lowest, within market value", function()
        local ns = t.fresh()
        local step = { price = 1350, minPrice = 1000, value = 1500 }
        local c = ns.Live.CheckPost(step, { row(1400, 10), row(1200, 3, { own = true }) })
        t.eq({ c.lowest, c.price, c.ok, c.notLowest }, { 1400, 1399, true, false })
        c = ns.Live.CheckPost(step, { row(2000, 1) }) -- capped at market value
        t.eq(c.price, 1500)
        c = ns.Live.CheckPost(step, {}) -- nothing listed
        t.eq({ c.lowest, c.price, c.ok }, { nil, 1500, true })
        c = ns.Live.CheckPost(step, { row(1200, 1) }) -- 0.9 x value is the floor: not the lowest
        t.eq({ c.price, c.ok, c.notLowest }, { 1350, true, true })
        c = ns.Live.CheckPost({ price = 1350, minPrice = 1300, value = 1500 }, { row(1250, 1) })
        t.eq({ c.price, c.ok }, { 1350, false }) -- undercutting would sell below break-even
    end)

    local function plan()
        return {
            kind = "most", title = "Most gold by deadline",
            steps = {
                { type = "buy", where = "own", key = "4338", itemId = 4338, qty = 20, price = 956, avgBuy = 775 },
                { type = "post", where = "own", key = "4338", itemId = 4338, qty = 20, price = 1350, minPrice = 816,
                    value = 1500, depends = { 1 } },
                { type = "buy", where = "own", key = "15226", itemId = 15226, qty = 1, price = 2941 },
                { type = "vendor", where = "own", key = "15226", itemId = 15226, qty = 1, price = 3000, depends = { 3 } },
                { type = "travel", where = "neutral" },
            },
        }
    end

    t.it("follows steps in order and counts progress", function()
        local ns = t.fresh()
        local Run = ns.Run
        local run = Run.New(plan(), 1000)
        t.eq(run.startedAt, 1000)
        local s = Run.Current(run)
        t.eq(s.index, 1)
        t.eq(Run.Progress(run, s, 12), false)
        t.eq(Run.Current(run).index, 1)
        t.eq(Run.Progress(run, s, 20), true)
        t.eq(Run.Current(run).index, 2)
        t.eq({ Run.Counts(run) }, { 1, 5 })
    end)

    t.it("lists the next steps in the order you'd reach them, and the last one finished", function()
        local ns = t.fresh()
        local R = ns.Run
        local function step(type, depends, extra)
            local s = { type = type, qty = 1, price = 1, depends = depends }
            for k, v in pairs(extra or {}) do
                s[k] = v
            end
            return s
        end
        -- 4 is a cooldown cast ready once its reagent (2) is bought: it jumps ahead of 3. 5 waits
        -- for its cooldown, and 6 for 5: after everything else.
        local run = R.New({ kind = "most", title = "Most", steps = { step("travel"), step("buy"), step("buy"),
            step("craft", { 2 }, { cooldown = 100 }), step("craft", { 2 }, { cooldown = 100, readyAt = 5000 }),
            step("post", { 5 }), step("post", { 3 }) } }, 1000)
        local function order(first, limit)
            local list = {}
            for i, s in ipairs(R.Upcoming(run, 1000, first, limit)) do
                list[i] = s.index
            end
            return list
        end
        t.eq(order(run.steps[1]), { 2, 4, 3, 7, 5, 6 })
        t.eq(order(run.steps[1], 2), { 2, 4 })
        t.eq(order(nil, 1), { 1 }, "no step to start after")
        -- It matches what Current gives as each is finished.
        t.eq(R.LastFinished(run), nil)
        for _, index in ipairs({ 1, 2, 4, 3, 7 }) do
            t.eq(R.Current(run, 1000).index, index)
            R.Complete(run, run.steps[index], true)
            t.eq(R.LastFinished(run).index, index)
        end
        t.eq(R.Current(run, 1000), nil, "the rest waits for the cooldown")
        R.Skip(run, run.steps[5]) -- takes 6 along: the skip is what Undo should reopen
        t.eq(R.LastFinished(run).index, 5)
        R.Undo(run, run.steps[5])
        t.eq({ run.steps[6].status, R.LastFinished(run).index }, { "todo", 7 })
    end)

    t.it("a focused step goes first until it's done", function()
        local ns = t.fresh()
        local Run = ns.Run
        local run = Run.New(plan(), 0)
        t.eq(Run.ReadyFor(run, 4338, "own").index, 1)
        t.eq(Run.ReadyFor(run, 4338, "neutral"), nil)
        t.eq(Run.ReadyFor(run, 15226).index, 3)
        Run.Focus(run, run.steps[3])
        t.eq(Run.Current(run).index, 3)
        Run.Progress(run, run.steps[3], 1)
        t.eq(Run.Current(run).index, 1, "plan order resumes")
        t.eq(run.focus, nil)
        t.eq(Run.NextFor(run, 15226).index, 4) -- the buy is done; its vendor sale is next
        t.eq(Run.Blocker(run, run.steps[2]).index, 1)
        t.eq(Run.Blocker(run, run.steps[4]), nil)
        t.eq(Run.ReadyFor(run, 15226), nil, "vendor sales aren't AH steps")
    end)

    t.it("replanning keeps the sells for what you hold", function()
        local ns = t.fresh()
        local Run = ns.Run
        local p = plan()
        p.steps[6] = { type = "post", where = "neutral", key = "4338", itemId = 4338, qty = 5, price = 1400,
            minPrice = 900, value = 1500, depends = { 1 } }
        local old = Run.New(p, 0)
        Run.Progress(old, old.steps[1], 8) -- 8 of 20 Mageweave bought, step still open
        Run.Progress(old, old.steps[3], 1) -- the green bought: its vendor sale is ready
        local fresh = { kind = "most", title = "Most gold by deadline", steps = {
            { type = "buy", where = "own", key = "999", itemId = 999, qty = 3, price = 100 },
            { type = "post", where = "own", key = "999", itemId = 999, qty = 3, price = 200, minPrice = 120,
                value = 220, depends = { 1 } },
        } }
        local run, carried = Run.Replan(old, fresh, 50)
        t.eq(carried, 3)
        local shape = {}
        for i, s in ipairs(run.steps) do
            t.eq(s.index, i)
            shape[i] = string.format("%s %s %s %s", s.type, s.where, tostring(s.itemId), tostring(s.qty))
        end
        t.eq(shape, {
            "post own 4338 8", -- capped to the 8 bought
            "vendor own 15226 1",
            "buy own 999 3",
            "post own 999 3",
            "travel neutral nil nil", -- added: the new plan has no trip
            "post neutral 4338 5",
        })
        t.eq(run.steps[4].depends, { 3 }, "the new plan's depends are renumbered")
        t.eq(run.steps[1].depends, {}, "carried steps don't wait for the old buy")
        t.eq(Run.Current(run).index, 1)
        t.eq(run.startedAt, 50)
    end)

    t.it("replanning drops sales of what you held, so the new plan's settings decide them", function()
        local ns = t.fresh()
        local Run = ns.Run
        -- A held post from your bags, one after collecting from the bank, a bought item's post,
        -- and a craft's.
        local old = Run.New({ kind = "quickest", title = "Quickest", steps = {
            { type = "post", where = "own", key = "4338", itemId = 4338, qty = 20 },
            { type = "collect", where = "bank", qty = 5, items = { { key = "765", itemId = 765, qty = 5 } } },
            { type = "post", where = "own", key = "765", itemId = 765, qty = 5, depends = { 2 } },
            { type = "buy", where = "own", key = "999", itemId = 999, qty = 3 },
            { type = "post", where = "own", key = "999", itemId = 999, qty = 3, depends = { 4 } },
            { type = "craft", where = "any", key = "118", itemId = 118, qty = 2, makes = 2 },
            { type = "vendor", where = "own", key = "118", itemId = 118, qty = 2, depends = { 6 } },
        } }, 0)
        Run.Complete(old, old.steps[2])
        Run.Complete(old, old.steps[4], true)
        Run.Complete(old, old.steps[6], true)
        t.eq({ Run.Carries(old, old.steps[1]), Run.Carries(old, old.steps[3]), Run.Carries(old, old.steps[5]),
            Run.Carries(old, old.steps[7]) }, { false, false, true, true })
        local run, carried = Run.Replan(old, { kind = "quickest", title = "Quickest", steps = {} }, 10)
        t.eq(carried, 2)
        local keys = {}
        for _, st in ipairs(run.steps) do
            keys[#keys + 1] = st.type .. ":" .. tostring(st.key)
        end
        t.eq(keys, { "post:999", "vendor:118" })
        -- Carried once, carried again on the next Replan.
        t.eq(Run.Carries(run, run.steps[1]), true)
    end)

    t.it("suggests a replan for new data, a skipped buy, or more gold", function()
        local ns = t.fresh()
        local Run = ns.Run
        local run = Run.New(plan(), 0)
        run.dataAt, run.goldAt = 1000, 50000
        t.eq(Run.ReplanReason(run, 1000, 50000), nil)
        t.eq(Run.ReplanReason(run, 1000, 20000), nil, "gold spent on buys is expected")
        t.eq(Run.ReplanReason(run, 1000, 60000), nil, "+20% is not enough")
        t.eq(Run.ReplanReason(run, 1000, 61000), "you have more gold than when it was made")
        t.eq(Run.ReplanReason(run, 4600, 50000), "new market data since this plan was made")
        Run.Skip(run, run.steps[3])
        t.eq(Run.ReplanReason(run, 1000, 50000), "a skipped buy left its gold unused")
        local small = Run.New(plan(), 0)
        small.goldAt = 100
        t.eq(Run.ReplanReason(small, nil, 5000), nil, "+50s isn't worth a replan, whatever the share")
        t.eq(Run.ReplanReason(Run.New(plan(), 0), 9999, 1e9), nil, "older runs without stamps: no suggestion")
    end)

    t.it("replanning sells what you hold after the trip to your faction's AH", function()
        local ns = t.fresh()
        local Run = ns.Run
        local old = Run.New(plan(), 0)
        Run.Progress(old, old.steps[1], 20)
        local fresh = { kind = "most", title = "Most gold by deadline", steps = {
            { type = "travel", where = "own", start = true },
            { type = "buy", where = "own", key = "999", itemId = 999, qty = 3, price = 100 },
            { type = "post", where = "own", key = "999", itemId = 999, qty = 3, price = 200, minPrice = 120,
                value = 220, depends = { 2 } },
        } }
        local run = Run.Replan(old, fresh, 0)
        local types = {}
        for i, s in ipairs(run.steps) do
            types[i] = s.type .. ":" .. tostring(s.itemId or s.where)
        end
        t.eq(types, { "travel:own", "post:4338", "buy:999", "post:999" })
        t.eq(run.steps[4].depends, { 3 })
        t.eq(run.steps[1].start, true)
    end)

    t.it("caps the sell steps when a buy got fewer units", function()
        local ns = t.fresh()
        local Run = ns.Run
        local run = Run.New(plan(), 0)
        local buy = Run.Current(run)
        t.eq(Run.Retarget(run, buy, 8), false) -- a live check found 8 at or below the max
        t.eq(buy.qty, 8)
        t.eq(Run.Retarget(run, buy, 30), false) -- more appeared: back up to the plan, not past it
        t.eq(buy.qty, 20)
        Run.Progress(run, buy, 6)
        Run.Complete(run, buy, true) -- Done pressed after 6
        t.eq(run.steps[2].qty, 6)
        t.eq(run.steps[2].plannedQty, 20)
    end)

    t.it("trusts Done on a buy with nothing tracked", function()
        local ns = t.fresh()
        local run = ns.Run.New(plan(), 0)
        ns.Run.Complete(run, ns.Run.Current(run), true)
        t.eq(run.steps[2].qty, 20)
        t.eq(run.steps[2].status, "todo")
    end)

    t.it("skipping a buy skips what depends on it", function()
        local ns = t.fresh()
        local Run = ns.Run
        local run = Run.New(plan(), 0)
        Run.Skip(run, Run.Current(run))
        t.eq(run.steps[2].status, "skipped")
        t.eq(Run.Current(run).index, 3)
        Run.Complete(run, Run.Current(run), true)
        Run.Complete(run, Run.Current(run), true)
        t.eq(Run.Current(run).type, "travel")
        Run.Complete(run, Run.Current(run))
        t.eq(Run.Current(run), nil)
        t.eq({ Run.Counts(run) }, { 5, 5 })
    end)

    t.it("undoes a skip, reopening the steps it skipped", function()
        local ns = t.fresh()
        local Run = ns.Run
        local run = Run.New(plan(), 0)
        Run.Skip(run, run.steps[1])
        t.eq(Run.Undo(run, run.steps[1]), true)
        t.eq({ run.steps[1].status, run.steps[2].status }, { "todo", "todo" })
        t.eq(run.steps[1].undo, nil)
        t.eq(Run.Current(run).index, 1)
        t.eq(Run.Undo(run, run.steps[1]), false, "already open")
    end)

    t.it("undoes a Done, uncapping its sale but keeping what's been done since", function()
        local ns = t.fresh()
        local Run = ns.Run
        local run = Run.New(plan(), 0)
        Run.Progress(run, run.steps[1], 6)
        Run.Complete(run, run.steps[1], true) -- Done pressed after 6: the post caps at 6
        Run.Progress(run, run.steps[2], 2) -- 2 posted since
        Run.Undo(run, run.steps[1])
        t.eq({ run.steps[1].status, run.steps[1].done }, { "todo", 6 })
        t.eq({ run.steps[2].qty, run.steps[2].done }, { 20, 2 })
        -- A sale finished since stays finished (and capped) when its buy reopens.
        Run.Complete(run, run.steps[1], true)
        t.eq(run.steps[2].qty, 6)
        Run.Complete(run, run.steps[2], true)
        Run.Undo(run, run.steps[1])
        t.eq({ run.steps[2].status, run.steps[2].qty }, { "done", 6 })
    end)

    t.it("undoes a step counted to its target from zero, and one finished without a record", function()
        local ns = t.fresh()
        local Run = ns.Run
        local run = Run.New(plan(), 0)
        Run.Progress(run, run.steps[3], 1) -- bought the 1: done by itself
        t.eq(run.steps[3].status, "done")
        Run.Undo(run, run.steps[3])
        t.eq({ run.steps[3].status, run.steps[3].done }, { "todo", 0 }, "else the next count finishes it again")
        run.steps[5].status = "done" -- an older save: no record
        t.eq(Run.Undo(run, run.steps[5]), true)
        t.eq(run.steps[5].status, "todo")
    end)
end
