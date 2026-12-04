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

    t.it("a transmute casts once, and not while on cooldown", function()
        local ns, data = t.fresh()
        local ctx = context(ns, data, { known = { [17187] = true } })
        local c = ns.Candidates.EvaluateCraft(ctx, 17187, "own")
        t.eq({ c.crafts, c.qty, c.cooldown, c.cdCategory }, { 1, 1, 169200, 310 })
        ctx = context(ns, data, { known = { [17187] = true }, ready = { [17187] = false } })
        t.eq(ns.Candidates.EvaluateCraft(ctx, 17187, "own"), nil)
        t.eq(ns.Candidates.EvaluateCraft(ctx, 7428, "own"), nil, "an enchant makes no item")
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
        t.truthy(#most.strengths > 0)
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
