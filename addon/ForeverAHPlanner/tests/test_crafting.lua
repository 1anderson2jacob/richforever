-- Tests for 2c planning: selling what you hold, crafting from known recipes, and the steps
-- that come out of them (Candidates.EvaluateHeld / EvaluateCraft / FromHoldings, Plans).
-- Fixture: Minor Healing Potion (2330) = Peacebloom + Silverleaf + Empty Vial (vendor, 4c);
-- Transmute: Arcanite (17187) = Thorium Bar + Arcane Crystal, 47 h cooldown.

return function(t)
    local GOLD = 10000

    local function entry(n, class, bound)
        return { n = n, b = bound or 0, c = class or 7 }
    end

    --- Holdings as Holdings.Merge returns them: bags and bank.
    local function holdings(ns, bags, bank)
        return ns.Holdings.Merge({ bags = { items = bags or {} }, bank = { items = bank or {} } })
    end

    local function context(ns, data, opts)
        return ns.Candidates.Context(data, data.houses["normal-alliance"], data.houses["normal-blackwater"], 3, opts)
    end

    local function env(data, overrides)
        local e = {
            data = data, own = data.houses["normal-alliance"], neutral = data.houses["normal-blackwater"],
            gold = 100 * GOLD, goldTarget = 1 * GOLD, windowDays = 3, maxCapital = 0, sessionMinutes = 60,
            historyDays = 9, learningDays = 3, learning = false, stale = false,
        }
        for k, v in pairs(overrides or {}) do
            e[k] = v
        end
        return e
    end

    local function reagent(c, key)
        for _, g in ipairs(c.reagents) do
            if g.key == key then
                return g
            end
        end
    end

    local function stepsOf(plan, kind)
        local list = {}
        for _, s in ipairs(plan.steps) do
            if s.type == kind then
                list[#list + 1] = s
            end
        end
        return list
    end

    t.it("crafts potions from bought herbs and vendor vials while each one pays", function()
        local ns, data = t.fresh()
        local c = ns.Candidates.EvaluateCraft(context(ns, data, { known = { [2330] = true } }), 2330, "own")
        t.eq({ c.kind, c.key, c.src, c.sink, c.spellId }, { "craft", "118", "craft", "own", 2330 })
        -- The potion's sell cap is 25% of 80 a day over 3 days = 60, and each cast still pays.
        t.eq({ c.crafts, c.qty }, { 60, 60 })
        local bloom, vial = reagent(c, "2447"), reagent(c, "3371")
        t.eq({ bloom.need, bloom.held, bloom.ah, bloom.vendor }, { 60, 0, 60, 0 })
        t.eq({ vial.vendor, vial.ah }, { 60, 0 }, "vials come from a vendor")
        t.eq(c.cost, bloom.ahCost + reagent(c, "765").ahCost + 60 * 4)
        t.eq(c.capital, c.cost + 60 * c.deposit)
        t.eq(c.profit, c.revenue - c.depositLoss - c.cost)
        t.truthy(bloom.maxBuy >= ns.Market.PriceAt(ns.Market.Depth(ns.Market.View(ns.DataFile.FieldIndex(data),
            data.houses["normal-alliance"], "2447")), 60), "max price at least the planned marginal one")
        t.truthy(c.minSell * 0.95 * 60 >= c.cost, "break-even covers the reagents")
        t.eq(c.uses, {})
        t.eq(c.takes, { ["2447"] = 60, ["765"] = 60 })
    end)

    t.it("a reagent's max price leaves the last cast paying, however cheap the first units were", function()
        -- 13 Dec 2026: Silk Cloth "up to 2s 49c" for Heavy Silk Bandages a vendor buys at 4s (2
        -- Silk each). Here a vendor pays 110 a potion; Peacebloom's cheap units (from 20) make the
        -- craft pay well, its later ones (56-58) only just.
        local ns, data = t.fresh()
        data.static["118"].vendorSell = 110
        data.houses["normal-alliance"].items["2447"] = { 60, 20, 500, 150, 0.7, 0, 0.05, 0.9, 56, 58, 60 }
        local c = ns.Candidates.EvaluateCraft(context(ns, data, { known = { [2330] = true } }), 2330, "vendor")
        t.truthy(c and c.crafts > 50, "casts past the cheap Peacebloom")
        local bloom, leaf = reagent(c, "2447"), reagent(c, "765")
        local Market = ns.Market
        local fields = ns.DataFile.FieldIndex(data)
        local function marginal(key, units)
            return Market.PriceAt(Market.Depth(Market.View(fields, data.houses["normal-alliance"], key)), units)
        end
        t.truthy(bloom.maxBuy >= marginal("2447", bloom.ah) and leaf.maxBuy >= marginal("765", leaf.ah),
            "max prices at least the planned marginal ones")
        -- A cast whose herbs both cost their max price still pays, with the vendor margin to spare.
        t.truthy((bloom.maxBuy + leaf.maxBuy + 4) * (1 + ns.Candidates.VENDOR_MARGIN) <= 110,
            "a cast at the max prices pays: " .. bloom.maxBuy .. " + " .. leaf.maxBuy)
    end)

    t.it("uses held reagents first, counting what they'd sell for", function()
        local ns, data = t.fresh()
        local held = holdings(ns, { ["2447"] = entry(30) }, { ["765"] = entry(20) })
        local c = ns.Candidates.EvaluateCraft(context(ns, data, { held = held, known = { [2330] = true } }), 2330, "own")
        local bloom, leaf = reagent(c, "2447"), reagent(c, "765")
        t.eq({ bloom.held, bloom.ah, leaf.held, leaf.ah }, { 30, 30, 20, 40 })
        t.eq(c.uses, { ["2447"] = 30, ["765"] = 20 })
        -- Opportunity cost: Peacebloom value 60 after the 5% cut = 57; Silverleaf 40 -> 38.
        t.eq(c.opp, 30 * 57 + 20 * 38)
    end)

    t.it("a transmute casts each time it comes ready in the window, waiting for a running cooldown", function()
        local ns, data = t.fresh()
        local C = ns.Candidates
        local H = 3600
        -- 47 h: now and at 47 h in 3 days (the second leaves 25 h to sell); once in 1 day.
        t.eq(C.CooldownCasts(47 * H, 0, 3), 2)
        t.eq(C.CooldownCasts(47 * H, 0, 1), 1)
        t.eq(C.CooldownCasts(47 * H, 30 * H, 3), 1, "ready in 30 h: one cast, at 30 h")
        t.eq(C.CooldownCasts(47 * H, 66 * H + 1, 3), 0, "ready too late to sell what it makes")
        -- 1 h (Iron to Gold): one session a day, a cast at its start and each hour within it.
        t.eq(C.CooldownCasts(H, 0, 3, 60), 6)
        t.eq(C.CooldownCasts(H, 0, 1, 150), 3)
        t.eq(C.CooldownCasts(H, 0, 3), 6, "an hour's session by default")

        local ctx = context(ns, data, { known = { [17187] = true } })
        local c = C.EvaluateCraft(ctx, 17187, "own")
        -- Arcanite sells 3.1 a day: a cap of 2 in 3 days, and both casts pay.
        t.eq({ c.crafts, c.qty, c.cooldown, c.cdCategory, c.readyIn }, { 2, 2, 169200, 310, nil })
        t.truthy(c.days <= 3 - 47 / 48, "the bars sell over the window left at the middle cast")
        ctx = context(ns, data, { known = { [17187] = true }, now = 1000, readyAt = { [17187] = 1000 + 30 * H } })
        c = C.EvaluateCraft(ctx, 17187, "own")
        t.eq({ c.crafts, c.readyIn }, { 1, 30 * H })
        ctx = context(ns, data, { known = { [17187] = true }, now = 1000, readyAt = { [17187] = 1000 + 70 * H } })
        t.eq(C.EvaluateCraft(ctx, 17187, "own"), nil, "not ready within the window")
        ctx = context(ns, data, { known = { [17187] = true }, ready = { [17187] = false } })
        t.eq(C.EvaluateCraft(ctx, 17187, "own"), nil, "on cooldown for an unknown time")
        t.eq(C.EvaluateCraft(ctx, 7428, "own"), nil, "an enchant makes no item")
    end)

    t.it("gold is in hand after the last cast, the sale and, for AH gold, an hour in the mail", function()
        local ns, data = t.fresh()
        local C = ns.Candidates
        local H, D = 3600, 86400
        t.eq({ C.CastAt(47 * H, 0, 0), C.CastAt(47 * H, 0, 1), C.CastAt(47 * H, 30 * H, 0) }, { 0, 47 * H, 30 * H })
        -- 1 h cooldown, 60 min sessions: two casts a session, one session a day.
        t.eq({ C.CastAt(H, 0, 1, 60), C.CastAt(H, 0, 2, 60), C.CastAt(H, 0, 5, 60) }, { H, D, 2 * D + H })
        local ctx = context(ns, data, { known = { [17187] = true, [2330] = true } })
        local arcanite = C.EvaluateCraft(ctx, 17187, "own")
        t.eq(arcanite.madeDays, 47 / 24, "the second bar is made at 47 h")
        t.eq(arcanite.goldDays, 47 / 24 + arcanite.days + 1 / 24)
        local potions = C.EvaluateCraft(ctx, 2330, "own")
        t.eq({ potions.madeDays, potions.goldDays }, { 0, potions.days + 1 / 24 }, "no cooldown: made now")
        local flip = C.Evaluate(ctx, "4338", "own", "own")
        t.eq(flip.goldDays, flip.days + 1 / 24)
        local vendor = C.Evaluate(ctx, "15226", "own", "vendor")
        t.eq(vendor.goldDays, 0, "a vendor pays at once")
        local plans = ns.Plans.BuildAll(env(data, { known = { [17187] = true } }))
        t.truthy(plans.most.goldDays >= arcanite.goldDays, "the plan's gold comes in with its last bar")
    end)

    t.it("while sale data is learning, plans sell a third of the usual share, two thirds on day 2", function()
        local ns, data = t.fresh()
        t.eq(ns.Market.LearningScale(0, 3), 1 / 3)
        t.eq(ns.Market.LearningScale(1, 3), 1 / 3)
        t.eq(ns.Market.LearningScale(2, 3), 2 / 3)
        t.eq(ns.Market.LearningScale(9, 3), 1)
        t.eq(ns.Market.LearningScale(nil, nil), 1)
        local function potions(days)
            local ctx = context(ns, data, { known = { [2330] = true }, historyDays = days, learningDays = 3 })
            return ns.Candidates.EvaluateCraft(ctx, 2330, "own").crafts
        end
        -- 80 sold a day over 3 days: 25% is 60; a third of that is 20.
        t.eq({ potions(1), potions(2), potions(3) }, { 20, 40, 60 })
        -- In a plan too: the potions (a reagent buy each) stay at a third.
        local learning = ns.Plans.BuildAll(env(data, { historyDays = 1, learning = true, known = { [2330] = true } }))
        for _, a in ipairs(learning.most.actions) do
            if a.spellId == 2330 then
                t.truthy(a.crafts <= 20, "potions while learning: " .. a.crafts)
            end
        end
    end)

    t.it("sells held trade goods; never gear, soulbound or reserved units", function()
        local ns, data = t.fresh()
        local held = holdings(ns, { ["4338"] = entry(40), ["15226"] = entry(1, 4), ["2589"] = entry(10, 7, 10) })
        local ctx = context(ns, data, { held = held, reserve = { ["4338"] = 15 } })
        local c = ns.Candidates.EvaluateHeld(ctx, "4338", "own")
        t.eq({ c.kind, c.src, c.qty, c.cost, c.avgBuy }, { "held", "held", 25, 0, 0 }, "40 held, 15 already planned")
        t.eq(c.profit, c.revenue - c.depositLoss)
        t.eq(c.minSell, math.ceil(250 / 0.95), "never below what a vendor pays")
        t.eq(ns.Candidates.EvaluateHeld(ctx, "15226", "own"), nil, "gear isn't sold as it is")
        t.eq(ns.Candidates.EvaluateHeld(ctx, "2589", "own"), nil, "soulbound")
        -- Mageweave nets far more on the AH than at a vendor: no vendor sale offered.
        for _, cand in ipairs(ns.Candidates.FromHoldings(ctx)) do
            t.truthy(not (cand.key == "4338" and cand.sink == "vendor"), "no vendor sale when the AH pays more")
        end
    end)

    t.it("a bar you hold is sold alongside the transmute's, within what the market takes", function()
        local ns, data = t.fresh()
        -- One Arcanite Bar in the bags, and the transmute ready (the user, 7 Dec 2026: the bar
        -- was left out because the transmute's sale took "Arcanite at the Alliance AH").
        local held = holdings(ns, { ["12360"] = entry(1) })
        local most = ns.Plans.BuildAll(env(data, { held = held, known = { [17187] = true } })).most
        local heldSale, craft
        for _, c in ipairs(most.actions) do
            if c.key == "12360" and c.kind == "held" then
                heldSale = c
            elseif c.key == "12360" and c.kind == "craft" then
                craft = c
            end
        end
        t.truthy(heldSale and craft, "both: the bar you hold and the transmute")
        t.eq(heldSale.sink, craft.sink, "at the same auction house")
        local posts = 0
        for _, s in ipairs(most.steps) do
            if s.type == "post" and s.key == "12360" then
                posts = posts + 1
            end
        end
        t.eq(posts, 1 + craft.crafts, "a post for the held bar, and one after each cast")
        -- Their units together stay within the market's share.
        local ctx = ns.Candidates.Context(data, data.houses["normal-alliance"], data.houses["normal-blackwater"], 3, {})
        local dst = ns.Market.View(ctx.fields, data.houses["normal-alliance"], "12360")
        t.truthy(heldSale.qty + craft.qty <= ns.Market.SellCap(dst, 3, ctx.capScale))
    end)

    t.it("a short cooldown's casts are planned within your session a day, not back to back", function()
        local ns, data = t.fresh()
        data.recipes["17187"][7] = 3600 -- the transmute as a 1 h cooldown, like Iron to Gold
        data.houses["normal-alliance"].items["12360"][4] = 30 -- sales a day: room for every cast
        local held = holdings(ns, {}, {})
        local most = ns.Plans.BuildAll(env(data, { held = held, known = { [17187] = true }, now = 1000 })).most
        local casts = {}
        for _, s in ipairs(most.steps) do
            if s.type == "craft" and s.spellId == 17187 then
                casts[#casts + 1] = s
            end
        end
        -- A 60 min session a day: casts at its start and an hour in, each of 3 days (the user,
        -- 7 Dec 2026: six casts showed as one an hour, five hours of waiting).
        t.eq(#casts, 6)
        local want = { nil, 1000 + 3600, 1000 + 86400, 1000 + 86400 + 3600, 1000 + 2 * 86400, 1000 + 2 * 86400 + 3600 }
        for i, s in ipairs(casts) do
            t.eq(s.readyAt, want[i], "cast " .. i)
            t.eq(s.later, i > 1 or nil, "only the ready cast is in sequence, cast " .. i)
        end
        -- Today's minutes leave out the casts on later days (2 to 6 start at or after the session's end).
        local c
        for _, a in ipairs(most.actions) do
            if a.spellId == 17187 then
                c = a
            end
        end
        local each = ns.Candidates.CRAFT_SETUP_MINUTES + ns.Candidates.CRAFT_MINUTES + ns.Candidates.POST_MINUTES
        t.eq(c.laterMinutes, 5 * each)
        t.eq(ns.Plans.TodayMinutes(c), c.minutes - 5 * each)
    end)

    t.it("a cast not ready yet goes in the Later section with its post, under a heading", function()
        local ns, data = t.fresh()
        local held = holdings(ns, {}, {})
        local most = ns.Plans.BuildAll(env(data, { held = held, known = { [17187] = true }, now = 1000,
            readyAt = { [17187] = 1000 + 35 * 3600 } })).most
        local first
        for _, s in ipairs(most.steps) do
            if s.type == "craft" and s.spellId == 17187 then
                first = first or s
            end
        end
        t.truthy(first and first.later, "the first cast, 35 h away, is later")
        t.eq(first.readyAt, 1000 + 35 * 3600)
        -- Everything after it is later too: its post, and any later casts with theirs.
        for i = first.index, #most.steps do
            t.truthy(most.steps[i].later, "step " .. i)
            t.truthy(most.steps[i].type == "craft" or most.steps[i].type == "post", most.steps[i].type)
        end
        for i = 1, first.index - 1 do
            t.truthy(not most.steps[i].later, "step " .. i)
        end
        local post = most.steps[first.index + 1]
        t.eq({ post.type, post.key, post.depends }, { "post", "12360", { first.index } })
        local lines = ns.PlanWindow and ns.PlanWindow.StepLines(most) or nil
        if lines then
            t.eq(lines[first.index], ns.PlanWindow.LATER .. ":")
        end
    end)

    t.it("plans craft from held herbs instead of selling them, and sell held goods before buying more", function()
        local ns, data = t.fresh()
        local held = holdings(ns, { ["2447"] = entry(30), ["4338"] = entry(40) }, { ["765"] = entry(20) })
        local plans = ns.Plans.BuildAll(env(data, { held = held, known = { [2330] = true, [17187] = true } }))
        local most = plans.most
        local kinds = {}
        for _, c in ipairs(most.actions) do
            kinds[c.key .. ":" .. c.kind] = true
            t.truthy(not (c.kind == "held" and (c.key == "2447" or c.key == "765")), "herbs go into potions")
            t.truthy(not (c.key == "4338" and c.kind == "flip"), "no Mageweave bought while you hold some to sell")
        end
        t.truthy(kinds["118:craft"] and kinds["12360:craft"] and kinds["4338:held"], "potions, a transmute, held cloth")
        -- Clocks start first: the held cloth is posted before anything is bought.
        local firstBuy, clothPost
        for _, s in ipairs(most.steps) do
            if s.type == "buy" and not firstBuy then
                firstBuy = s.index
            elseif s.type == "post" and s.key == "4338" then
                clothPost = s.index
            end
        end
        t.truthy(clothPost < firstBuy, "held cloth posted at step " .. clothPost .. ", first buy at " .. firstBuy)
        -- Cast twice in the window: a step per cast (the user, 7 Dec 2026), each with its own post.
        local casts, posts = {}, {}
        for _, s in ipairs(most.steps) do
            if s.type == "craft" and s.spellId == 17187 then
                casts[#casts + 1] = s
            elseif s.type == "post" and s.key == "12360" then
                posts[#posts + 1] = s
            end
        end
        t.eq(#casts, 2)
        t.eq({ casts[1].qty, casts[1].castNo, casts[1].casts, casts[1].readyAt, casts[1].recurring }, { 1, 1, 2, nil, nil },
            "the first cast, ready now")
        t.eq({ casts[2].qty, casts[2].castNo, casts[2].readyAt, casts[2].depends }, { 1, 2, 169200, { casts[1].index } },
            "the second, a cooldown after the first")
        t.eq(#posts, 2)
        t.eq({ posts[1].depends, posts[2].depends }, { { casts[1].index }, { casts[2].index } }, "a post after each cast")
        -- In plan order (the user, 7 Dec 2026): the second cast, 47 h away, comes after everything
        -- you can do now, at the end, right before its post.
        t.eq({ casts[2].index, posts[2].index }, { #most.steps - 1, #most.steps })
        t.truthy(posts[1].index < casts[2].index, "the first bar is posted before the second cast")
        -- Steps: get the Silverleaf from the bank, go to the AH, buy the rest of the herbs, buy
        -- vials, craft, post the potions.
        local collect = stepsOf(most, "collect")
        t.eq(#collect, 1)
        t.eq({ collect[1].where, collect[1].qty }, { "bank", 20 })
        t.eq(collect[1].items, { { key = "765", itemId = 765, qty = 20 } })
        t.eq(most.steps[1].type, "collect", "collect before going to the AH")
        t.eq(most.steps[2].type, "travel")
        local potion
        for _, s in ipairs(stepsOf(most, "craft")) do
            if s.itemId == 118 then
                potion = s
            end
        end
        t.eq({ potion.qty, potion.makes, potion.spellId }, { 60, 60, 2330 })
        local deps = {}
        for _, d in ipairs(potion.depends) do
            deps[most.steps[d].type .. ":" .. tostring(most.steps[d].key)] = true
        end
        t.eq(deps, { ["collect:nil"] = true, ["buy:2447"] = true, ["buy:765"] = true, ["vendorbuy:3371"] = true })
        local vials = stepsOf(most, "vendorbuy")[1]
        t.eq({ vials.qty, vials.price, vials.where }, { 60, 4, "vendor" })
        -- Every buy shows a risk: a reagent's is its craft's.
        for _, s in ipairs(most.steps) do
            if s.type == "buy" or s.type == "vendorbuy" or s.type == "craft" then
                t.truthy(s.risk and s.risk.level, "risk on step " .. s.index .. " (" .. s.type .. ")")
            end
        end
        local post
        for _, s in ipairs(stepsOf(most, "post")) do
            if s.itemId == 118 then
                post = s
            end
        end
        t.eq(post.depends, { potion.index })
        t.eq(vials.risk, potion.risk, "the vials' risk is the potion craft's")
        t.eq(post.qty, 60)
        t.eq(most.notes.time, "6 min of it casting", "60 casts at 6 s, the game not saying")
    end)

    t.it("the quickest plan sells a craft at the AH when that nets more, not to a vendor for being instant", function()
        local ns, data = t.fresh()
        -- A vendor pays half the potion's market value, and the AH sells them within 6 h (like
        -- Gold Bars on Alliance, 1,000 a day): the AH is no slower, so it wins on profit.
        data.static["118"].vendorSell = 150
        data.houses["normal-alliance"].items["118"][4] = 2000
        local ctx = context(ns, data, { known = { [2330] = true } })
        local ah, vendor = ns.Candidates.EvaluateCraft(ctx, 2330, "own"), ns.Candidates.EvaluateCraft(ctx, 2330, "vendor")
        t.truthy(vendor and ah.profit - ah.risk > vendor.profit, "the AH nets more after risk")
        t.eq(ah.days, 0.25, "and sells within 6 h")
        local quickest = ns.Plans.BuildAll(env(data, { known = { [2330] = true }, goldTarget = 1000 * GOLD })).quickest
        local sink
        for _, c in ipairs(quickest.actions) do
            if c.spellId == 2330 then
                sink = c.sink
            end
        end
        t.eq(sink, "own")
    end)

    t.it("finds recipes to learn from the AH: known professions, enough skill, not known, listed", function()
        local ns, data = t.fresh()
        data.recipeSources = nil -- AH and recorded trainers only (sources: test_sources.lua)
        local function learnable(opts)
            return ns.Candidates.Learnable(context(ns, data, opts))
        end
        local list = learnable({ professions = { [171] = 280 }, known = { [2330] = true } })
        t.eq(#list, 1)
        t.eq({ list[1].key, list[1].spellId, list[1].level, list[1].price }, { "12958", 17187, 275, 90000 })
        t.eq(#learnable({ professions = { [171] = 270 } }), 0, "skill too low")
        t.eq(#learnable({ professions = { [171] = 280 }, known = { [17187] = true } }), 0, "already known")
        t.eq(#learnable({ professions = {} }), 0, "Alchemy's recipes never read: can't tell it isn't known")
        t.eq(#learnable({ professions = { [171] = 280 }, skip = { ["12958@own"] = true } }), 0, "a skipped buy")
        local c = ns.Candidates.EvaluateLearn(context(ns, data, { professions = { [171] = 280 } }), list[1], "own")
        local craft = ns.Candidates.EvaluateCraft(context(ns, data, {}), 17187, "own")
        t.eq(c.profit, craft.profit - 90000, "the recipe's price comes off the craft's profit")
        t.eq(c.capital, craft.capital + 90000)
        t.eq(c.learn.perDay, (craft.profit - craft.risk) / 3)
        t.eq(c.learn.payback, 90000 / c.learn.perDay)
    end)

    t.it("the Investments plan buys and learns recipes that pay back in time, quickest first", function()
        local ns, data = t.fresh()
        data.recipeSources = nil -- AH and recorded trainers only (sources: test_sources.lua)
        local e = env(data, { professions = { [171] = 280 }, known = { [2330] = true }, paybackDays = 14 })
        local invest = ns.Plans.BuildAll(e).invest
        t.eq(#invest.actions, 1)
        local l = invest.actions[1].learn
        t.truthy(l.payback > 3 and l.payback <= 14, "pays back in " .. l.payback .. " days")
        t.eq({ invest.capital, invest.perDay, invest.payback }, { 90000, l.perDay, 90000 / l.perDay })
        local kinds = {}
        for _, s in ipairs(invest.steps) do
            kinds[#kinds + 1] = s.type
        end
        t.eq(kinds, { "travel", "buy", "learn" })
        local buy, learn = invest.steps[2], invest.steps[3]
        t.eq({ buy.itemId, buy.teaches, buy.avgBuy, buy.level }, { 12958, 17187, 90000, 275 })
        t.eq(buy.price, math.floor(math.min(2 * 90000, l.perDay * 14)), "the most to pay still pays back in 14 days")
        t.eq({ learn.spellId, learn.depends }, { 17187, { 2 } })
        t.eq(invest.notes.perDay, "after risk")
        -- A shorter limit leaves it out, and says so.
        local strict = ns.Plans.BuildAll(env(data, { professions = { [171] = 280 }, paybackDays = 3 })).invest
        t.eq(#strict.actions, 0)
        t.truthy(strict.mainRisk:find("pays back within 3 days"), strict.mainRisk)
        -- Not enough gold for the recipe.
        t.eq(#ns.Plans.BuildAll(env(data, { professions = { [171] = 280 }, gold = 10000 })).invest.actions, 0)
    end)

    t.it("the Most gold plan learns a recipe when crafting pays it back within its window", function()
        local ns, data = t.fresh()
        data.recipeSources = nil -- AH and recorded trainers only (sources: test_sources.lua)
        local short = ns.Plans.BuildAll(env(data, { professions = { [171] = 280 }, windowDays = 3 })).most
        for _, c in ipairs(short.actions) do
            t.truthy(not c.learn, "3 days of transmutes don't repay the recipe")
        end
        local long = ns.Plans.BuildAll(env(data, { professions = { [171] = 280 }, windowDays = 14 })).most
        local learned
        for _, c in ipairs(long.actions) do
            learned = learned or c.learn
        end
        t.truthy(learned, "over 14 days they do")
        local buy, learn, craft
        for _, s in ipairs(long.steps) do
            if s.type == "buy" and s.teaches then
                buy = s
            elseif s.type == "learn" then
                learn = s
            elseif s.type == "craft" and s.spellId == 17187 then
                craft = craft or s -- the first cast
            end
        end
        t.truthy(buy and learn and craft, "buy the recipe, learn it, craft")
        t.eq(learn.depends, { buy.index })
        local dependsOnLearn = false
        for _, d in ipairs(craft.depends) do
            dependsOnLearn = dependsOnLearn or d == learn.index
        end
        t.truthy(dependsOnLearn, "the craft waits for the recipe")
        t.truthy(buy.index < learn.index and learn.index < craft.index)
    end)

    t.it("the Quickest plan learns a recipe too when it's among the fastest money", function()
        local ns, data = t.fresh()
        -- Minor Healing Potion from a trainer for 1c, not known: its potions are quick money.
        local trainers = { [2330] = { cost = 100, level = 1 } }
        local e = env(data, { professions = { [171] = 280 }, trainers = trainers, goldTarget = 100 * GOLD })
        local quickest = ns.Plans.BuildAll(e).quickest
        local learned
        for _, c in ipairs(quickest.actions) do
            if c.learn and c.spellId == 2330 then
                learned = c
            end
        end
        t.truthy(learned, "learns Minor Healing Potion")
        local train, craft
        for _, st in ipairs(quickest.steps) do
            if st.type == "train" then
                train = st
            elseif st.type == "craft" and st.spellId == 2330 then
                craft = st
            end
        end
        t.truthy(train and craft and train.index < craft.index, "trained before the potions are made")
        -- A goal reached without it: Quickest stops there and buys no recipe.
        local small = ns.Plans.BuildAll(env(data, { professions = { [171] = 280 }, trainers = trainers,
            goldTarget = 50 })).quickest
        t.truthy(small.reached)
        for _, c in ipairs(small.actions) do
            t.truthy(not c.learn, "no recipe for a 50c goal")
        end
    end)

    t.it("trainer recipes: learnable at your skill, trained in one step, first in the Investments plan", function()
        local ns, data = t.fresh()
        data.recipeSources = nil -- AH and recorded trainers only (sources: test_sources.lua)
        local trainers = { [2330] = { cost = 100, level = 1 }, [17187] = { cost = 50000, level = 285 } }
        local list = ns.Candidates.Learnable(context(ns, data, { professions = { [171] = 280 }, trainers = trainers,
            known = { [17187] = true } }))
        t.eq(#list, 1, "Arcanite is known (and at 285 needs more skill)")
        t.eq({ list[1].spellId, list[1].price, list[1].trainer, list[1].skillLine }, { 2330, 100, true, 171 })
        local e = env(data, { professions = { [171] = 280 }, trainers = trainers, paybackDays = 14 })
        local invest = ns.Plans.BuildAll(e).invest
        local kinds = {}
        for _, s in ipairs(invest.steps) do
            kinds[#kinds + 1] = s.type
        end
        -- The potion from the trainer (a trip there first, 7 Dec 2026: untimed, as it isn't
        -- recorded), then the Arcanite recipe from the AH.
        t.eq(kinds, { "travel", "train", "travel", "buy", "learn" })
        local train = invest.steps[2]
        t.eq({ train.spellId, train.price, train.skillLine, train.where, train.level }, { 2330, 100, 171, "trainer", 1 })
        t.truthy(train.payback < 1, "a 1s recipe pays back at once")
        -- Only trainer recipes: no trip to the AH, just the one to the trainer.
        data.recipeItems = {}
        local only = ns.Plans.BuildAll(e).invest
        t.eq({ #only.steps, only.steps[1].where, only.steps[2].type }, { 2, "trainer", "train" })
        -- The Most plan trains it before crafting with it.
        local most = ns.Plans.BuildAll(env(data, { professions = { [171] = 280 }, trainers = trainers })).most
        local trainStep, potion
        for _, s in ipairs(most.steps) do
            if s.type == "train" then
                trainStep = s
            elseif s.type == "craft" and s.spellId == 2330 then
                potion = s
            end
        end
        t.truthy(trainStep and potion, "train, then craft")
        local waits = false
        for _, d in ipairs(potion.depends) do
            waits = waits or d == trainStep.index
        end
        t.truthy(waits, "the craft waits for the training")
    end)

    t.it("skill-up chance: orange always, gray never, yellow to gray in a straight line", function()
        local ns = t.fresh()
        local L = ns.Leveling
        local r = { yellow = 55, gray = 95 }
        t.eq({ L.Chance(r, 40), L.Chance(r, 55), L.Chance(r, 75), L.Chance(r, 85), L.Chance(r, 95), L.Chance(r, 120) },
            { 1, 1, 0.5, 0.25, 0, 0 })
        t.eq(L.Chance({ yellow = 0, gray = 0 }, 1), 0, "no thresholds in the data: no points")
        local log = {}
        ns.Holdings.LogSkillUp(log, 0.62, true)
        ns.Holdings.LogSkillUp(log, 0.68, false)
        ns.Holdings.LogSkillUp(log, 1, true)
        t.eq(log[6], { casts = 2, ups = 1, predicted = 0.62 + 0.68 })
        t.eq(log[10], { casts = 1, ups = 1, predicted = 1 })
    end)

    --- Alchemy for leveling tests: Minor Healing Potion (known, yellow 55, gray 95) and a made-up
    --- trainer recipe, Twin Potion (Peacebloom only, yellow 100, gray 140, learned at 90).
    local function levelingCtx(ns, data, opts)
        data.recipes["900010"] = { 118, 1, { ["2447"] = 1 }, 171, 100, 140, 0, 0 }
        local o = { known = { [2330] = true, [17187] = true }, trainers = { [900010] = { cost = 50, level = 90 } },
            professions = { [171] = 60 }, professionMax = { [171] = 150 } }
        for k, v in pairs(opts or {}) do
            o[k] = v
        end
        return ns.Candidates.Context(data, data.houses["normal-alliance"], data.houses["normal-blackwater"], 7, o)
    end

    t.it("levels along the cheapest path, learning a trainer recipe on the way when it pays", function()
        local ns, data = t.fresh()
        local L = ns.Leveling
        local ctx = levelingCtx(ns, data)
        local path = L.Path(ctx, 171, 60, 120)
        t.eq(#path.segments, 2)
        local a, b = path.segments[1], path.segments[2]
        t.eq({ a.spellId, a.from, a.to, b.spellId, b.from, b.to }, { 2330, 60, 90, 900010, 90, 120 },
            "the potion until the trainer recipe opens at 90 (it's orange there), never the transmute")
        local expected = 0
        for skill = 60, 89 do
            expected = expected + 1 / L.Chance({ yellow = 55, gray = 95 }, skill)
        end
        t.eq(a.casts, math.ceil(expected - 1e-9))
        local twin = 10 -- orange from 90 to 100
        for skill = 100, 119 do
            twin = twin + 40 / (140 - skill) -- then yellow: (140 - s) / 40
        end
        t.eq(b.casts, math.ceil(twin - 1e-9))
        t.eq(#path.learn, 1)
        t.eq({ path.learn[1].spellId, path.learn[1].price, path.learn[1].trainer, path.learn[1].at }, { 900010, 50, true, 90 })
        t.truthy(path.reagents["3371"].vendor and path.reagents["2447"].units == a.casts + b.casts, "vials from a vendor")
        t.eq(path.casts, a.casts + b.casts)
        -- Without the trainer recipe the potion turns gray at 95: no way past it.
        local stuck, at = L.Path(levelingCtx(ns, data, { trainers = {} }), 171, 60, 120)
        t.eq({ stuck, at }, { nil, 95 })
    end)

    t.it("Investments: level to a recipe that pays, then train it; /fahp level's plan only levels", function()
        local ns, data = t.fresh()
        local unlocks = ns.Leveling.Unlocks(levelingCtx(ns, data))
        t.eq(#unlocks, 1)
        local c = unlocks[1]
        t.eq({ c.spellId, c.learn.trainer, c.leveling.from, c.leveling.to }, { 900010, true, 60, 90 })
        t.eq(c.learn.total, math.max(0, c.leveling.cost) + 50)
        t.eq(c.learn.payback, c.learn.total / c.learn.perDay)
        local e = env(data, { known = { [2330] = true }, trainers = { [900010] = { cost = 50, level = 90 } },
            professions = { [171] = 60 }, professionMax = { [171] = 150 }, paybackDays = 14 })
        local invest = ns.Plans.BuildAll(e).invest
        local kinds = {}
        for _, s in ipairs(invest.steps) do
            kinds[#kinds + 1] = s.type .. (s.key and (":" .. s.key) or "")
        end
        t.eq(kinds, { "travel", "buy:2447", "buy:765", "vendorbuy:3371", "level", "travel", "train:118" },
            "herbs and vials for leveling, leveling, then to the trainer for the recipe it unlocks (Arcanite's needs 275)")
        -- Its max price still pays back within the 14 days, the leveling counted.
        local l = invest.actions[1].learn
        t.truthy((math.max(0, invest.actions[1].leveling.cost) + l.maxBuy) / l.perDay <= 14, "pays back in time at its max")
        local level = invest.steps[5]
        t.eq({ level.from, level.to, level.skillLine, level.qty }, { 60, 90, 171, 30 })
        t.eq(level.depends, { 1, 2, 3, 4 })
        t.eq(invest.steps[7].depends, { 5 })
        t.eq(invest.notes.time, "levels 60 to 90 first")
        local path = ns.Leveling.Path(levelingCtx(ns, data), 171, 60, 120)
        local plan = ns.Plans.LevelPlan(path, "Level Alchemy to 120")
        kinds = {}
        for _, s in ipairs(plan.steps) do
            kinds[#kinds + 1] = s.type
        end
        t.eq(kinds, { "travel", "buy", "buy", "vendorbuy", "level", "train", "level" },
            "level to 90, train the new recipe, level on")
        t.eq({ plan.steps[5].to, plan.steps[7].from, plan.steps[7].to }, { 90, 90, 120 })
    end)

    --- An item on the Alliance AH at `price` (mv, min, p10, p25, mvMed all that), 100 listed.
    local function listItem(data, key, price)
        data.houses["normal-alliance"].items[key] = { price, price, 100, 50, 0.5, 0, 0.1, 0.8, price, price, price }
        data.static[key] = data.static[key] or { vendorSell = 1, vendorBuy = 0, stackable = true }
    end

    t.it("ranks: trained, read from a book or earned by a quest, with the level each needs", function()
        local ns, data = t.fresh()
        local R = ns.Ranks
        local ctx = levelingCtx(ns, data, { playerLevel = 30, faction = "Alliance" })
        -- Alchemy at 150: Expert at any trainer, its cost not seen yet; Artisan needs level 35.
        local expert = R.Next(ctx, 171, 150)
        t.eq({ expert.tier, expert.name, expert.to, expert.how, expert.price, expert.known, expert.where },
            { 3, "Expert", 225, "trainer", 0, false, nil })
        local artisan, why = R.Next(ctx, 171, 225)
        t.eq({ artisan, why }, { nil, "Artisan needs level 35" })
        t.eq({ R.Reach(ctx, 171, 75) }, { 225, { R.Next(ctx, 171, 75), expert }, "Artisan needs level 35" })
        t.eq({ R.Next(ctx, 171, 300) }, { nil, "at the top rank" })
        t.eq({ R.Next(ctx, 182, 150) }, { nil, "no rank rules for this profession" }, "Herbalism isn't planned")
        -- Recorded at a trainer: its cost counts; Artisan's trainer is named.
        ctx = levelingCtx(ns, data, { playerLevel = 40, faction = "Alliance", rankCosts = { [171] = { [4] = 50000 } } })
        artisan = R.Next(ctx, 171, 225)
        t.eq({ artisan.price, artisan.known, artisan.where }, { 50000, true, "Kylanna Windwhisper, Feathermoon Stronghold (Feralas)" })
        -- Expert Cooking's book: from its vendor (1g) unless the AH sells it for at most twice that.
        local book = R.Next(ctx, 185, 150)
        t.eq({ book.how, book.itemId, book.price, book.fromAH, book.where }, { "book", 16072, 10000, nil,
            "Shandrina, Mystral Lake (Ashenvale)" })
        listItem(data, "16072", 13800)
        book = R.Next(levelingCtx(ns, data), 185, 150)
        t.eq({ book.price, book.fromAH, book.key }, { 13800, true, "16072" })
        listItem(data, "16072", 25000)
        t.eq(R.Next(levelingCtx(ns, data), 185, 150).fromAH, nil, "over twice the vendor's price: the vendor")
        -- Artisan Cooking's quest: its items priced on the AH; one not on it stops the rank.
        local _, missing = R.Next(levelingCtx(ns, data, { playerLevel = 60 }), 185, 225)
        t.eq(missing, "Artisan's quest wants item 7974, which has no price", "the first by id")
        listItem(data, "12207", 500)
        listItem(data, "7974", 100)
        listItem(data, "8932", 1500)
        local quest = R.Next(levelingCtx(ns, data, { playerLevel = 60 }), 185, 225)
        t.eq({ quest.how, quest.quest, quest.price, quest.items["8932"].units },
            { "quest", "Clamlette Surprise", 12 * 500 + 10 * 100 + 20 * 1500, 20 })
        t.eq(R.HowText(quest, "Cooking"), "Artisan Cooking from the quest Clamlette Surprise (Dirge Quikcleave, Gadgetzan"
            .. " inn (Tanaris))")
    end)

    t.it("counts each recipe's real cast time, and plans only the casts a session has time for", function()
        local ns, data = t.fresh()
        local C = ns.Candidates
        local seconds = 30
        local opts = { known = { [2330] = true }, castSeconds = function() return seconds end,
            held = holdings(ns, { ["2447"] = entry(100), ["765"] = entry(100) }) }
        local slow = C.EvaluateCraft(context(ns, data, opts), 2330, "own")
        seconds = nil
        local unknown = C.EvaluateCraft(context(ns, data, opts), 2330, "own")
        t.eq({ slow.castMinutes, unknown.castMinutes, slow.crafts }, { 0.5, C.CRAFT_MINUTES, unknown.crafts })
        t.near(slow.minutes - unknown.minutes, slow.crafts * (0.5 - C.CRAFT_MINUTES), 1e-9)
        seconds = 0
        t.eq(C.CastMinutes(context(ns, data, opts), 2330), C.CRAFT_MINUTES, "0: the game doesn't know")
        -- Deadline: the casts that fit the hour, not none of them.
        seconds = 60
        opts.held = holdings(ns, { ["2447"] = entry(200), ["765"] = entry(200) })
        local most = ns.Plans.BuildAll(env(data, opts)).most
        local casts = 0
        for _, c in ipairs(most.actions) do
            casts = casts + (c.crafts or 0)
        end
        t.truthy(casts > 0 and casts < 60, casts)
        t.truthy(most.todayMinutes <= 60, most.todayMinutes)
        t.eq(most.notes.time, casts .. " min of it casting")
    end)

    t.it("leveling's time counts casting, buying and learning", function()
        local ns, data = t.fresh()
        local C, L = ns.Candidates, ns.Leveling
        local quick = L.Path(levelingCtx(ns, data), 171, 60, 120)
        local slow = L.Path(levelingCtx(ns, data, { castSeconds = function() return 60 end }), 171, 60, 120)
        t.near(quick.castMinutes, quick.casts * C.CRAFT_MINUTES, 1e-9)
        t.eq(slow.castMinutes, slow.casts)
        t.near(slow.minutes - quick.minutes, slow.castMinutes - quick.castMinutes, 1e-9)
        local buys = 0
        for _, u in pairs(quick.reagents) do
            buys = buys + (math.ceil(u.units) > u.held and 1 or 0)
        end
        t.truthy(buys > 0)
        t.truthy(quick.minutes >= quick.castMinutes + buys * C.BUY_MINUTES + #quick.learn * C.LEARN_MINUTES, quick.minutes)
    end)

    t.it("leveling past the maximum gains the next rank there, then levels on", function()
        local ns, data = t.fresh()
        local L = ns.Leveling
        -- Alchemy 60 of 75: to 120 needs Journeyman at 75 (recorded at 5s).
        local ctx = levelingCtx(ns, data, { professionMax = { [171] = 75 }, playerLevel = 60,
            rankCosts = { [171] = { [2] = 500 } } })
        t.eq({ L.Reach(ctx, 171) }, { 300 })
        local path = L.Path(ctx, 171, 60, 120)
        local same = L.Path(levelingCtx(ns, data), 171, 60, 120) -- maximum 150: no rank on the way
        t.eq(#path.ranks, 1)
        t.eq({ path.ranks[1].tier, path.ranks[1].at, path.ranks[1].to, path.ranks[1].price }, { 2, 75, 150, 500 })
        t.eq(path.cost, same.cost + 500)
        t.eq(path.spend, same.spend + 500)
        t.eq(path.minutes, same.minutes + ns.Ranks.MINUTES.trainer)
        t.eq(#same.ranks, 0)
        -- Too low a level for the rank: no path past 75, and why.
        local low = levelingCtx(ns, data, { professionMax = { [171] = 75 }, playerLevel = 5 })
        t.eq({ L.Path(low, 171, 60, 120) }, { nil, 75, "Journeyman needs level 10" })
        t.eq({ L.Reach(low, 171) }, { 75, "Journeyman needs level 10" })
        -- The plan: level to 75, train Journeyman (paid there), level to 90, train the recipe, on to 120.
        local plan = ns.Plans.LevelPlan(path, "Level Alchemy to 120")
        local kinds = {}
        for _, s in ipairs(plan.steps) do
            kinds[#kinds + 1] = s.type .. (s.type == "level" and (":" .. s.from .. "-" .. s.to) or "")
        end
        t.eq(kinds, { "travel", "buy", "buy", "vendorbuy", "level:60-75", "rank", "level:75-90", "train",
            "level:90-120" })
        local rank = plan.steps[6]
        t.eq({ rank.where, rank.how, rank.tier, rank.from, rank.to, rank.price, rank.gold, rank.costKnown, rank.depends },
            { "trainer", "trainer", 2, 75, 150, 500, -500, true, { 5 } })
        t.eq(plan.steps[7].depends[1], 6, "leveling on waits for the rank")
        -- At the maximum already (First Aid 225 of 225 is the user's case): the rank comes first.
        local atMax = L.Path(levelingCtx(ns, data, { professions = { [171] = 75 }, professionMax = { [171] = 75 },
            playerLevel = 60 }), 171, 75, 90)
        local steps = ns.Plans.LevelPlan(atMax, "x").steps
        t.eq({ steps[#steps - 1].type, steps[#steps].type }, { "rank", "level" })
        t.truthy(ns.Plans.LevelPlan(atMax, "x").mainRisk:find("Journeyman's training cost isn't known yet"),
            "a cost not seen yet is said")
    end)

    t.it("a rank's book bought on the AH and a quest's items join the trip to the AH", function()
        local ns, data = t.fresh()
        -- A made-up Cooking recipe that levels from 1 to 300 on Peacebloom alone.
        data.recipes["900030"] = { 118, 1, { ["2447"] = 1 }, 185, 299, 300, 0, 0 }
        listItem(data, "16072", 13800)
        listItem(data, "12207", 500)
        listItem(data, "7974", 100)
        listItem(data, "8932", 1500)
        local ctx = levelingCtx(ns, data, { known = { [900030] = true }, professions = { [185] = 140 },
            professionMax = { [185] = 150 }, playerLevel = 60 })
        local path = ns.Leveling.Path(ctx, 185, 140, 240)
        t.eq(#path.ranks, 2, "Expert from the book at 150, Artisan from the quest at 225")
        t.eq(path.reagents["8932"].units, 20, "the quest's cheese bought with the reagents")
        local plan = ns.Plans.LevelPlan(path, "Level Cooking to 240")
        local kinds = {}
        for _, s in ipairs(plan.steps) do
            kinds[#kinds + 1] = s.type .. ((s.key and (":" .. s.key)) or (s.how and (":" .. s.how)) or "")
        end
        t.eq(kinds, { "travel", "buy:16072", "buy:12207", "buy:2447", "buy:7974", "buy:8932", "level", "rank:book",
            "level", "rank:quest", "level" })
        local read, quest = plan.steps[8], plan.steps[10]
        t.eq({ read.where, read.gold, read.depends }, { "bags", 0, { 7, 2 } }, "read the book bought at step 2")
        t.eq({ quest.where, quest.gold, quest.items }, { "quest", 0,
            { { itemId = 7974, qty = 10 }, { itemId = 8932, qty = 20 }, { itemId = 12207, qty = 12 } } })
    end)

    t.it("Expert Enchanting only at its trainer: the trip goes there, not to the trainer you recorded", function()
        local ns, data = t.fresh()
        local R = ns.Ranks
        local expert = R.Next(levelingCtx(ns, data, { playerLevel = 60, faction = "Alliance" }), 333, 150)
        t.eq({ expert.how, expert.npc, expert.zone }, { "trainer", "Kitta Firewind", "Elwynn Forest" })
        expert = R.Next(levelingCtx(ns, data, { playerLevel = 60, faction = "Horde" }), 333, 150)
        t.eq({ expert.npc, expert.zone }, { "Hgarth", "Stonetalon Mountains" })
        t.eq(R.Next(levelingCtx(ns, data, { playerLevel = 60 }), 171, 150).npc, nil, "Expert Alchemy: any trainer")
        local artisan = R.Next(levelingCtx(ns, data, { playerLevel = 60, faction = "Alliance" }), 333, 225)
        t.eq({ artisan.npc, artisan.zone }, { "Annora", "Badlands" })
        -- Leveling past 150: the Rank step names her.
        data.recipes["900040"] = { 0, 0, { ["2447"] = 1 }, 333, 299, 300, 0, 0 } -- levels 1 to 300 on Peacebloom
        local ctx = levelingCtx(ns, data, { known = { [900040] = true }, professions = { [333] = 140 },
            professionMax = { [333] = 150 }, playerLevel = 60, faction = "Alliance" })
        local plan = ns.Plans.LevelPlan(ns.Leveling.Path(ctx, 333, 140, 160), "Level Enchanting to 160")
        local rank
        for _, s in ipairs(plan.steps) do
            rank = s.type == "rank" and s or rank
        end
        t.eq({ rank.where, rank.named, rank.npc, rank.place }, { "trainer", true, "Kitta Firewind", "Elwynn Forest" })
        -- You recorded Lucan Cordell (Stormwind's enchanting trainer, who doesn't teach it): not him.
        local lucan = { skillLine = 333, npc = "Lucan Cordell", map = 1453, x = 0.53, y = 0.74, name = "Stormwind City" }
        local where = { places = { trainer = { lucan } } }
        t.eq({ ns.Travel.Needs(where, rank) }, { "trainer", {} }, "an untimed trip to her in Elwynn Forest")
        local kitta = { skillLine = 333, npc = "Kitta Firewind", map = 1429, x = 0.4, y = 0.86, name = "Elwynn Forest" }
        where.places.trainer[2] = kitta
        t.eq({ ns.Travel.Needs(where, rank) }, { "trainer", { kitta } }, "recorded: there")
        -- Journeyman is at any trainer: Lucan does.
        rank = { type = "rank", where = "trainer", skillLine = 333, tier = 2 }
        t.eq({ ns.Travel.Needs(where, rank) }, { "trainer", { lucan, kitta } })
    end)

    t.it("two transmutes in one cooldown category never share a plan", function()
        local ns, data = t.fresh()
        data.recipes["17559"] = { 12360, 1, { ["12359"] = 2 }, 171, 275, 290, 82800, 310 } -- a made-up second one
        local plans = ns.Plans.BuildAll(env(data, { known = { [17187] = true, [17559] = true } }))
        local casts = 0
        for _, c in ipairs(plans.most.actions) do
            if c.cdCategory == 310 then
                casts = casts + 1
            end
        end
        t.eq(casts, 1)
    end)

    t.it("the workstation setting leaves out recipes that need an uncommon workstation", function()
        local ns, data = t.fresh()
        local function craft(station, opts)
            data.recipes["2330"][9] = station
            opts = opts or {}
            opts.known = { [2330] = true }
            return ns.Candidates.EvaluateCraft(context(ns, data, opts), 2330, "own")
        end
        t.truthy(craft(2263), "crafted at workstations by default (as before)")
        t.eq(craft(2263, { stations = false }), nil, "an Alchemy Laboratory recipe is left out when off")
        t.truthy(craft(1, { stations = false }), "an anvil is everywhere")
        t.truthy(craft(0, { stations = false }), "no workstation")
        -- Leveling doesn't count it either: without the potion nothing gives Alchemy a point at 60.
        data.recipes["2330"][9] = 2263
        t.truthy(ns.Leveling.Path(levelingCtx(ns, data), 171, 60, 120))
        t.eq(ns.Leveling.Path(levelingCtx(ns, data, { stations = false }), 171, 60, 120), nil)
    end)

    t.it("a craft needing a tool you don't hold is left out; one in your bank or a better one serves", function()
        local ns, data = t.fresh()
        local function craft(tools)
            data.recipes["2330"][10] = { { 9149, 13503 } } -- a Philosopher's Stone, or an Alchemist's Stone
            return ns.Candidates.EvaluateCraft(context(ns, data, { known = { [2330] = true }, tools = tools }), 2330, "own")
        end
        t.eq(craft({}), nil, "no stone")
        t.truthy(craft({ [9149] = "bank" }), "in the bank: held")
        t.truthy(craft({ [13503] = "bags" }), "the better stone serves")
        t.truthy(craft(nil), "what you hold isn't known: not checked")
        -- What you hold, whatever the settings say: bags, bank and warband bank, not the mailbox.
        local tools = ns.Holdings.Tools({ bags = { items = { ["6218"] = { n = 1, b = 1 } } },
            bank = { items = { ["6339"] = { n = 1, b = 1 }, ["6218"] = { n = 1, b = 1 } } },
            mail = { items = { ["5956"] = { n = 1, b = 0 } } } }, { items = { ["7005"] = { n = 1, b = 0 } } })
        t.eq(tools, { [6218] = "bags", [6339] = "bank", [7005] = "warband" })
    end)

    t.it("leveling uses the reagents you hold first: buys only the rest, collects them from the bank", function()
        local ns, data = t.fresh()
        local none = ns.Leveling.Path(levelingCtx(ns, data), 171, 60, 120)
        local herbs, vials = none.reagents["2447"], none.reagents["3371"]
        t.eq({ herbs.held, vials.held }, { 0, 0 })
        -- 10 Peacebloom in your bags and 5 in the bank; more vials than the potions need.
        local held = { ["2447"] = { n = 15, b = 0, c = 7, bags = 10, bank = 5 },
            ["3371"] = { n = 500, b = 0, c = 7, bags = 500 } }
        local path = ns.Leveling.Path(levelingCtx(ns, data, { held = held }), 171, 60, 120)
        t.eq({ path.reagents["2447"].held, path.reagents["3371"].held }, { 15, vials.units })
        t.eq(path.spend, none.spend - 15 * herbs.price - vials.units * vials.price, "held units aren't paid for")
        t.eq(path.cost, none.cost, "using them still costs what they're worth")
        local plan = ns.Plans.LevelPlan(path, "Level Alchemy to 120", held)
        local kinds, buy = {}, nil
        for _, s in ipairs(plan.steps) do
            kinds[#kinds + 1] = s.type .. (s.key and (":" .. s.key) or "")
            buy = (s.type == "buy" and s.key == "2447") and s or buy
        end
        t.eq(kinds, { "collect", "travel", "buy:2447", "buy:765", "level", "train", "level" },
            "the 5 from the bank first; no vials bought")
        t.eq({ plan.steps[1].where, plan.steps[1].items[1].qty }, { "bank", 5 })
        t.eq(buy.qty, herbs.units - 15)
        t.eq(plan.steps[5].depends, { 2, 1, 3, 4 }, "levels after collecting and buying")
        -- Holding all of them: no trip to the AH for them.
        held["2447"], held["765"] = { n = 999, b = 0, c = 7, bags = 999 }, { n = 999, b = 0, c = 7, bags = 999 }
        path = ns.Leveling.Path(levelingCtx(ns, data, { held = held }), 171, 60, 120)
        kinds = {}
        for _, s in ipairs(ns.Plans.LevelPlan(path, "Level Alchemy to 120", held).steps) do
            kinds[#kinds + 1] = s.type
        end
        t.eq(kinds, { "level", "train", "level" })
    end)

    t.it("leveling gets a tool it needs first: crafted (its recipe trained), bought, or the recipe isn't used", function()
        local ns, data = t.fresh()
        -- The trainer recipe opening at 90 needs a rod (item 900020), made by recipe 900021: two
        -- Peacebloom, trained at 60 for 10c (no skill-ups of its own: it isn't a leveling recipe).
        data.recipes["900021"] = { 900020, 1, { ["2447"] = 2 }, 171, 0, 0, 0, 0, 0, {} }
        local function ctx(opts)
            local c = levelingCtx(ns, data, opts)
            data.recipes["900010"][9], data.recipes["900010"][10] = 0, { { 900020 } }
            return c
        end
        local trainers = { [900010] = { cost = 50, level = 90 }, [900021] = { cost = 10, level = 60 } }
        local held = ns.Leveling.Path(ctx({ trainers = trainers, tools = { [900020] = "bank" } }), 171, 60, 120)
        t.eq(#held.tools, 0, "held (in the bank): nothing to get")
        local path = ns.Leveling.Path(ctx({ trainers = trainers, tools = {} }), 171, 60, 120)
        t.eq({ path.segments[2].spellId, path.segments[2].from }, { 900010, 90 }, "the same path")
        t.eq(#path.tools, 1)
        local tool = path.tools[1]
        t.eq({ tool.itemId, tool.how, tool.spellId, tool.at, tool.forSpell }, { 900020, "craft", 900021, 90, 900010 })
        local learnRod
        for _, l in ipairs(path.learn) do
            learnRod = l.spellId == 900021 and l or learnRod
        end
        t.eq({ #path.learn, learnRod.at, learnRod.price }, { 2, 90, 10 }, "its recipe trained")
        local peacebloom = path.reagents["2447"].price
        t.eq(path.reagents["2447"].units, held.reagents["2447"].units + 2, "its reagents bought with the rest")
        t.eq(path.cost, held.cost + 10 + 2 * peacebloom)
        -- The plan: at 90, train the recipe, train the rod's, craft the rod, then level on.
        local plan = ns.Plans.LevelPlan(path, "Level Alchemy to 120")
        local kinds = {}
        for _, s in ipairs(plan.steps) do
            kinds[#kinds + 1] = s.type .. (s.spellId and (":" .. s.spellId) or "")
        end
        t.eq(kinds, { "travel", "buy", "buy", "vendorbuy", "level", "train:900010", "train:900021", "craft:900021",
            "level" })
        local rod = plan.steps[8]
        t.eq({ rod.itemId, rod.qty, rod.tool, rod.toolFor, rod.reagents }, { 900020, 1, true, 900010,
            { { itemId = 2447, need = 2, bought = 0 } } })
        t.eq(rod.depends, { 7, 5, 2, 3, 4 }, "after its recipe, the stretch reaching 90 and the reagent buys")
        t.eq(plan.steps[9].depends[1], 8, "levels on with it")
        -- A recipe trained early (before reaching 90) doesn't free the next: it waits for the skill.
        local run = ns.Run.New(plan, 0)
        ns.Run.Complete(run, run.steps[6], true)
        t.eq(ns.Run.Blocker(run, run.steps[7]).index, 5, "still waits for the Level step to 90")
        -- No way to get it: the recipe isn't used, and the potion turns gray at 95.
        t.eq({ ns.Leveling.Path(ctx({ trainers = { [900010] = trainers[900010] }, tools = {} }), 171, 60, 120) },
            { nil, 95 })
        -- On the AH: bought with the reagents.
        listItem(data, "900020", 500)
        path = ns.Leveling.Path(ctx({ trainers = { [900010] = trainers[900010] }, tools = {} }), 171, 60, 120)
        t.eq({ path.tools[1].how, path.reagents["900020"].units, path.reagents["900020"].price }, { "ah", 1, 500 })
        t.eq(#path.learn, 1)
    end)

    t.it("leveling buys no more of a reagent than the AH lists, and crafts the rest when it can", function()
        -- 18 Dec 2026, the user: Dark Leather Gloves planned 57 Fine Leather Gloves with 2 listed.
        -- Here: a leveling recipe (900032, yellow 60, gray 100) using a Base (900030), 5 listed at
        -- 1s (dearer listings not counted), or made from two Peacebloom (60c each) by 900031.
        local ns, data = t.fresh()
        data.recipeSources, data.recipeItems = nil, {}
        data.recipes["900031"] = { 900030, 1, { ["2447"] = 2 }, 171, 0, 0, 0, 0, 0, {} }
        data.recipes["900032"] = { 0, 0, { ["900030"] = 1 }, 171, 60, 100, 0, 0, 0, {} }
        listItem(data, "900030", 100)
        data.houses["normal-alliance"].items["900030"][3] = 5
        local function ctx(known, held)
            return levelingCtx(ns, data, { known = known, trainers = {}, held = held })
        end
        local both = { [900031] = true, [900032] = true }
        t.eq(ns.Leveling.Supply(ctx(both), "900030"), 5)
        t.eq(ns.Leveling.Supply(ctx(both, { ["900030"] = { n = 3, b = 0, c = 7, bags = 3 } }), "900030"), 8,
            "what you hold counts too")
        local L = ns.Leveling
        local path = L.Path(ctx(both), 171, 60, 80)
        t.eq(#path.segments, 2, "bought while the listings last, then crafted")
        local a, b = path.segments[1], path.segments[2]
        t.eq({ a.spellId, a.from, a.to, b.spellId, b.from, b.to }, { 900032, 60, 63, 900032, 63, 80 })
        t.truthy(path.reagents["900030"].units <= 5, "never more than listed: " .. path.reagents["900030"].units)
        t.eq(path.reagents["900030"].units, a.casts)
        t.eq(#path.crafts, 1)
        local c = path.crafts[1]
        t.eq({ c.key, c.spellId, c.casts, c.makes, c.at, c.forSpell }, { "900030", 900031, b.casts, 1, 63, 900032 })
        t.eq(path.reagents["2447"].units, 2 * b.casts, "the Bases' Peacebloom bought with the rest")
        t.eq(path.casts, a.casts + 2 * b.casts)
        -- The plan: buy both, level to 63, make the Bases, level on with them.
        local plan = ns.Plans.LevelPlan(path, "Level Alchemy to 80")
        local kinds = {}
        for _, s in ipairs(plan.steps) do
            kinds[#kinds + 1] = s.type .. (s.key and (":" .. s.key) or "")
        end
        t.eq(kinds, { "travel", "buy:2447", "buy:900030", "level", "craft:900030", "level" })
        local craft = plan.steps[5]
        t.eq({ craft.spellId, craft.qty, craft.perCraft, craft.makes, craft.tool, craft.reagentFor, craft.reagents },
            { 900031, b.casts, 1, b.casts, nil, 900032, { { itemId = 2447, need = 2 * b.casts, bought = 0 } } })
        t.eq(craft.depends, { 4, 2, 3 }, "after the stretch to 63 and the buys")
        t.eq(plan.steps[6].depends[1], 5, "levels on with them")
        -- A scan that found none: every Base is crafted.
        data.houses["normal-alliance"].items["900030"][3] = 0
        path = L.Path(ctx(both), 171, 60, 80)
        t.eq({ #path.segments, path.reagents["900030"], path.crafts[1].at }, { 1, nil, 60 })
        -- None listed and no recipe for it: no way past 60.
        t.eq({ L.Path(ctx({ [900032] = true }), 171, 60, 80) }, { nil, 60 })
        -- Plenty listed: bought, nothing crafted (dearer to make).
        data.houses["normal-alliance"].items["900030"][3] = 500
        path = L.Path(ctx(both), 171, 60, 80)
        t.eq({ #path.segments, #path.crafts }, { 1, 0 })
    end)

    t.it("a craft must clear the minimum profit per step after risk", function()
        local ns, data = t.fresh()
        local c = ns.Candidates.EvaluateCraft(context(ns, data, { known = { [2330] = true } }), 2330, "own")
        local net = c.profit - c.risk - (c.opp or 0)
        t.truthy(net >= ns.Candidates.MIN_PROFIT, "clears the default 5s")
        local function at(minProfit)
            return ns.Candidates.EvaluateCraft(context(ns, data, { known = { [2330] = true }, minProfit = minProfit }),
                2330, "own")
        end
        t.eq(at(net + 1), nil)
        -- Bought at the max prices (every AH unit), it still makes the minimum (13 Dec 2026); a
        -- higher minimum takes fewer casts.
        local function worst(x)
            local spend = 0
            for _, g in ipairs(x.reagents) do
                spend = spend + g.vendor * g.vendorBuy + g.ah * (g.maxBuy or 0)
            end
            return x.revenue - x.depositLoss - x.risk - (x.opp or 0) - spend
        end
        local prev = math.huge
        for _, m in ipairs({ 0, 500, 1000, 1500, 2000, 3000 }) do
            local x = at(m)
            t.truthy(x, "pays at a minimum of " .. m)
            t.truthy(worst(x) >= m, "at the max prices: " .. worst(x) .. " >= " .. m)
            t.truthy(x.crafts <= prev, "no more casts for a higher minimum")
            prev = x.crafts
        end
    end)

    t.it("a recipe learned in a plan and its craft's reagents, all at their max prices, still make the minimum", function()
        local ns, data = t.fresh()
        data.recipeSources = nil
        local recipe = ns.Candidates.Learnable(context(ns, data, { professions = { [171] = 280 } }))[1]
        recipe.price = 2000 -- cheap enough to pay back within the 3-day window
        for _, m in ipairs({ 500, 1500 }) do
            local c = ns.Candidates.EvaluateLearn(context(ns, data, { professions = { [171] = 280 }, minProfit = m }),
                recipe, "own", nil, nil, true)
            t.truthy(c, "learned at a minimum of " .. m)
            local spend = c.learn.maxBuy
            for _, g in ipairs(c.reagents) do
                spend = spend + g.vendor * g.vendorBuy + g.ah * (g.maxBuy or 0)
            end
            local worst = c.revenue - c.depositLoss - c.risk - (c.opp or 0) - spend
            t.truthy(c.learn.maxBuy >= recipe.price, "the recipe's max price is at least its price")
            t.truthy(worst >= m, "at the max prices: " .. worst .. " >= " .. m)
        end
    end)

    t.it("without holdings or recipes, plans are as before", function()
        local ns, data = t.fresh()
        local before = ns.Plans.BuildAll(env(data))
        local after = ns.Plans.BuildAll(env(data, { held = {}, known = {} }))
        t.eq(#after.most.steps, #before.most.steps)
        t.eq(after.most.profit, before.most.profit)
    end)

    t.it("Replan keeps a bought item's post after the trip to the AH, behind collecting", function()
        local ns, data = t.fresh()
        local old = ns.Run.New({ kind = "most", title = "Most", steps = {
            { type = "buy", where = "own", key = "13926", itemId = 13926, qty = 1 },
            { type = "post", where = "own", key = "13926", itemId = 13926, qty = 1, depends = { 1 } },
        } }, 0)
        ns.Run.Complete(old, old.steps[1], true)
        local held = holdings(ns, { ["2447"] = entry(30) }, { ["765"] = entry(20) })
        local plan = ns.Plans.BuildAll(env(data, { held = held, known = { [2330] = true } })).most
        local run, carried = ns.Run.Replan(old, plan, 1)
        t.eq(carried, 1)
        t.eq({ run.steps[1].type, run.steps[2].type, run.steps[3].type, run.steps[3].key },
            { "collect", "travel", "post", "13926" })
        for _, s in ipairs(run.steps) do
            if s.type == "craft" then
                local kinds = {}
                for _, d in ipairs(s.depends) do
                    kinds[#kinds + 1] = run.steps[d].type
                end
                table.sort(kinds)
                t.eq(kinds, { "buy", "buy", "collect", "vendorbuy" }, "depends renumbered")
            end
        end
    end)

    --- A followed plan with a recurring transmute: buy its bars, an unrelated buy, the transmute
    --- (2 casts, 47 h apart), the bars' post, the other item's post.
    local function recurringRun(ns)
        return ns.Run.New({ kind = "most", title = "Most", steps = {
            { type = "buy", where = "own", key = "12359", itemId = 12359, qty = 2 },
            { type = "buy", where = "own", key = "4338", itemId = 4338, qty = 5 },
            { type = "craft", where = "any", key = "12360", itemId = 12360, spellId = 17187, qty = 2, perCraft = 1,
                cooldown = 169200, recurring = true, depends = { 1 },
                reagents = { { itemId = 12359, need = 2, bought = 2 } } },
            { type = "post", where = "own", key = "12360", itemId = 12360, qty = 2, depends = { 3 } },
            { type = "post", where = "own", key = "4338", itemId = 4338, qty = 5, depends = { 2 } },
        } }, 0)
    end

    t.it("a recurring cast goes first when ready, waits out its cooldown, and its post opens per bar", function()
        local ns = t.fresh()
        local Run = ns.Run
        local run = recurringRun(ns)
        local now = 1000
        t.eq(Run.Current(run, now).index, 1)
        Run.Complete(run, run.steps[1], true)
        t.eq(Run.Current(run, now).index, 3, "a ready cooldown cast starts its clock before the other buy")
        Run.Progress(run, run.steps[3], 1)
        Run.Cast(run.steps[3], now)
        t.eq({ run.steps[3].status, run.steps[3].readyAt }, { "todo", now + 169200 })
        t.eq(Run.WaitLeft(run.steps[3], now), 169200)
        t.eq(Run.Current(run, now).index, 2, "on with the plan while the cooldown runs")
        t.eq(Run.Blocker(run, run.steps[4]), nil, "one bar made: its post is open")
        t.eq(Run.Sellable(run, run.steps[4]), 1)
        Run.Complete(run, run.steps[2], true)
        Run.Progress(run, run.steps[4], 1)
        t.eq(run.steps[4].status, "todo")
        t.eq(Run.Blocker(run, run.steps[4]).index, 3, "posted what was made: waits for the next cast")
        Run.Complete(run, run.steps[5], true)
        t.eq(Run.Current(run, now), nil, "nothing to do now")
        local waiting, left = Run.NextWait(run, now)
        t.eq({ waiting.index, left }, { 3, 169200 })
        -- Another transmute of the category cast elsewhere pushes it back; an older reading doesn't.
        Run.SyncCooldowns(run, { [17187] = now + 169300 })
        t.eq(run.steps[3].readyAt, now + 169300)
        Run.SyncCooldowns(run, { [17187] = 0 })
        t.eq(run.steps[3].readyAt, now + 169300)
        now = now + 169300
        t.eq(Run.Current(run, now).index, 3, "ready again")
        Run.Progress(run, run.steps[3], 2)
        t.eq(run.steps[3].status, "done")
        t.eq(Run.Current(run, now).index, 4)
        t.eq(Run.Sellable(run, run.steps[4]), 2)
        t.eq(Run.Current(run), run.steps[4], "without a clock, time is ignored")
    end)

    t.it("a focused cooldown craft lets go while it waits; Replan keeps the bar made so far", function()
        local ns = t.fresh()
        local Run = ns.Run
        local run = recurringRun(ns)
        Run.Focus(run, run.steps[3]) -- cast before its bars were bought (you had some)
        t.eq(Run.Current(run, 1000).index, 3)
        Run.Progress(run, run.steps[3], 1)
        Run.Cast(run.steps[3], 1000)
        t.eq(Run.Current(run, 1000).index, 1, "focus dropped while it waits")
        -- Replan between casts: the bar made is posted by the new plan; the transmute is replanned.
        local new, carried = Run.Replan(run, { kind = "most", title = "Most", steps = {} }, 2000)
        t.eq(carried, 1)
        t.eq(run.steps[3].status, "done")
        local post
        for _, s in ipairs(new.steps) do
            if s.type == "post" then
                post = s
            end
        end
        t.eq({ post.key, post.qty, post.done }, { "12360", 1, 0 })
        -- Skipping the casts left still sells the bar made.
        local again = recurringRun(ns)
        Run.Progress(again, again.steps[3], 1)
        Run.Skip(again, again.steps[3])
        t.eq({ again.steps[3].status, again.steps[4].status, again.steps[4].qty }, { "done", "todo", 1 })
    end)

    t.it("a short vial buy shrinks the crafts using it in plan order; a waiting craft can be done now", function()
        local ns = t.fresh()
        local Run = ns.Run
        -- 13 vials: 5 for elixir A (which also waits for a herb buy), 8 for elixir B.
        local run = Run.New({ kind = "most", title = "Most", steps = {
            { type = "vendorbuy", where = "vendor", key = "3372", itemId = 3372, qty = 13 },
            { type = "buy", where = "own", key = "3356", itemId = 3356, qty = 10 },
            { type = "craft", where = "any", key = "3388", itemId = 3388, spellId = 3176, qty = 5, perCraft = 1,
                reagents = { { itemId = 3372, need = 5, bought = 5 }, { itemId = 3356, need = 10, bought = 10 } },
                depends = { 1, 2 } },
            { type = "craft", where = "any", key = "3389", itemId = 3389, spellId = 3177, qty = 8, perCraft = 1,
                reagents = { { itemId = 3372, need = 8, bought = 8 } }, depends = { 1 } },
            { type = "post", where = "own", key = "3388", itemId = 3388, qty = 5, depends = { 3 } },
            { type = "post", where = "own", key = "3389", itemId = 3389, qty = 8, depends = { 4 } },
        } }, 0)
        Run.Focus(run, run.steps[1])
        Run.Progress(run, run.steps[1], 5) -- bought 5 of 13
        Run.Complete(run, run.steps[1], true)
        t.eq(run.steps[3].qty, 5, "the first craft gets its 5 vials")
        t.eq({ run.steps[4].status, run.steps[6].status }, { "skipped", "skipped" }, "none left for the second")
        -- The first craft still waits for its herb buy, but you can do it now.
        t.eq(Run.Current(run).index, 2)
        Run.Focus(run, run.steps[3])
        t.eq(Run.Current(run).index, 3)
        Run.Progress(run, run.steps[3], 5)
        t.eq(run.steps[3].status, "done")
        t.eq(Run.Current(run).index, 2, "plan order resumes")
    end)
end
