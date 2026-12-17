-- Profession ranks (2d part 2): how a profession's maximum skill goes up, 75 points a rank, and
-- what the next rank costs and needs. Pure Lua 5.1 (no WoW API).
--
-- Forever keeps classic's four ranks (its client tables, build 1.60.1.71139, 6 Dec 2026: one
-- SKILL spell per rank and profession, tiers 1-4; no fifth). Crafting professions train every
-- rank; Artisan (225 to 300) only at one trainer per faction. Cooking and First Aid learn Expert
-- from a book (sold by one vendor, also on the AH) and Artisan from a quest. Trainer costs are
-- in no data and no guide: the addon uses what it records at a trainer, else counts nothing and
-- says so. Places and quests are from Forever guides (Warcraft Tavern, WoW-Professions,
-- Boostroom, 6 Dec 2026), to verify in game.

local _, ns = ...
ns = ns or {}

local Ranks = {}
ns.Ranks = Ranks

Ranks.NAMES = { "Apprentice", "Journeyman", "Expert", "Artisan" }
Ranks.POINTS = 75 -- each rank raises the maximum by 75
Ranks.TOP = 300
Ranks.MINUTES = { trainer = 1, book = 1, quest = 15 } -- the trip there isn't counted (like Train steps)
Ranks.BOOK_AH_STRETCH = 2 -- buy a rank's book on the AH unless it costs over twice the vendor's price

-- Crafting professions: trained everywhere up to Expert (Enchanting's Expert below);
-- Artisan at one trainer per faction.
local CRAFT = {
    [2] = { skill = 50, level = 10 },
    [3] = { skill = 125, level = 20 },
    [4] = { skill = 200, level = 35 },
}
local ARTISAN_TRAINERS = {
    [171] = { Alliance = "Kylanna Windwhisper, Feathermoon Stronghold (Feralas)", Horde = "Rogvar, Stonard (Swamp of Sorrows)" },
    [164] = { all = "Brikk Keencraft, Booty Bay (Stranglethorn Vale)" },
    [165] = { Alliance = "Drakk Stonehand, Aerie Peak (The Hinterlands)", Horde = "Hahrana Ironhide, Camp Mojache (Feralas)" },
    [197] = { Alliance = "Timothy Worthington, Theramore Isle (Dustwallow Marsh)",
        Horde = "Daryl Stack, Tarren Mill (Hillsbrad Foothills)" },
    [202] = { all = "Buzzek Bracketswing, Gadgetzan (Tanaris)" },
    [333] = { all = "Annora, Uldaman (Badlands)" },
}

--- How each rank above Apprentice is gained, per profession skill line: { how ("trainer",
--- "book", "quest"), skill (needed), level (character level needed), npc ({ Alliance, Horde }
--- or { all }: where; nil = any trainer of the profession), item and vendorPrice (a book), quest
--- and items ({ [itemKey] = units } handed in), note }.
Ranks.RULES = {
    [129] = { -- First Aid
        [2] = { how = "trainer", skill = 50, level = 10 },
        [3] = { how = "book", skill = 125, level = 0, item = 16084, vendorPrice = 10000,
            npc = { Alliance = "Deneb Walker, Stromgarde Keep (Arathi Highlands)",
                Horde = "Balai Lok'Wein, Brackenwall Village (Dustwallow Marsh)" } },
        [4] = { how = "quest", skill = 225, level = 35, quest = "Triage",
            npc = { Alliance = "Doctor Gustaf VanHowzen, Theramore Isle (Dustwallow Marsh)",
                Horde = "Doctor Gregory Victor, Hammerfall (Arathi Highlands)" },
            note = "Save 15 patients before 6 die with the Triage Bandages he gives you; he then trains Artisan" },
    },
    [185] = { -- Cooking
        [2] = { how = "trainer", skill = 50, level = 10 },
        [3] = { how = "book", skill = 125, level = 0, item = 16072, vendorPrice = 10000,
            npc = { Alliance = "Shandrina, Mystral Lake (Ashenvale)", Horde = "Wulan, Shadowprey Village (Desolace)" } },
        [4] = { how = "quest", skill = 225, level = 35, quest = "Clamlette Surprise",
            npc = { all = "Dirge Quikcleave, Gadgetzan inn (Tanaris)" },
            items = { ["12207"] = 12, ["7974"] = 10, ["8932"] = 20 }, -- Giant Egg, Zesty Clam Meat, Alterac Swiss
            note = "Hand in the items; the quest teaches Artisan" },
    },
}
for skillLine, artisan in pairs(ARTISAN_TRAINERS) do
    Ranks.RULES[skillLine] = {
        [2] = { how = "trainer", skill = CRAFT[2].skill, level = CRAFT[2].level },
        [3] = { how = "trainer", skill = CRAFT[3].skill, level = CRAFT[3].level },
        [4] = { how = "trainer", skill = CRAFT[4].skill, level = CRAFT[4].level, npc = artisan },
    }
end
-- Expert Enchanting only at one trainer per faction (17 Dec 2026, the user: the plan sent them to
-- Lucan Cordell, Stormwind, who doesn't teach it; his services read at skill 139 listed only
-- Journeyman). As in Classic; the data file's recipe sources agree: half of Enchanting's
-- Expert-range trainer recipes are taught only by these two (and Annora), no other profession's.
Ranks.RULES[333][3].npc = { Alliance = "Kitta Firewind, Tower of Azora (Elwynn Forest)",
    Horde = "Hgarth, Sun Rock Retreat (Stonetalon Mountains)" }

--- The rank a maximum skill means: 75 Apprentice (1) ... 300 Artisan (4).
function Ranks.TierOf(max)
    return math.floor((max or 0) / Ranks.POINTS)
end

--- Where a rule says to go, for `faction` ("Alliance" / "Horde"), or nil (any trainer).
function Ranks.Where(rule, faction)
    local npc = rule and rule.npc
    return npc and (npc.all or npc[faction or "Alliance"] or npc.Alliance) or nil
end

--- The NPC a rule names for `faction` and the zone they're in, from its "Name, place (Zone)" (nil
--- when the rule names none: any trainer of the profession). Trips go there (Travel.Needs).
function Ranks.NpcOf(rule, faction)
    local where = Ranks.Where(rule, faction)
    if not where then
        return nil
    end
    return string.match(where, "^([^,]+),") or where, string.match(where, "%(([^()]+)%)%s*$")
end

--- The rank a trainer service is (Holdings.SaveTrainer): from its subtext ("Artisan"), else the
--- skill it needs (50 Journeyman, 125 Expert, 200 or more Artisan).
function Ranks.TierOfService(sv)
    for tier, name in ipairs(Ranks.NAMES) do
        if sv.subtext and string.find(sv.subtext, name, 1, true) then
            return tier
        end
    end
    local skill = sv.level or 0
    return skill >= 200 and 4 or skill >= 125 and 3 or skill >= 50 and 2 or 1
end

--- A unit price for `key`: a vendor's when the data says one sells it, else the AH's value on
--- your faction's house, else `fallback`; nil when none.
local function unitPrice(ctx, key, fallback)
    local s = ctx.data.static[key]
    if s and (s.vendorBuy or 0) > 0 then
        return s.vendorBuy, true
    end
    local it = ns.Market.View(ctx.fields, ctx.houses.own, key)
    if it and it.value > 0 then
        return it.value, false
    end
    return fallback, fallback ~= nil
end

--- The rank after maximum `max` in profession `skillLine`, or nil and why not ("at the top rank",
--- "needs level 35", "no rank rules"). ctx (Candidates.Context) gives playerLevel, faction,
--- rankCosts ({ [skillLine] = { [tier] = copper } } recorded at trainers) and the market.
--- Returns { skillLine, tier, name, at (= max), to (the new maximum), how, skill, level, where,
--- npc and zone (Ranks.NpcOf),
--- quest, note, price (copper, everything it costs), known (false: a trainer's cost not seen
--- yet, counted as 0), itemId and key (a book), fromAH (the book bought on your AH), items
--- ({ [key] = { units, price, vendor } } a quest wants), minutes }.
function Ranks.Next(ctx, skillLine, max)
    if (max or 0) >= Ranks.TOP then
        return nil, "at the top rank"
    end
    local tier = Ranks.TierOf(max) + 1
    local rule = Ranks.RULES[skillLine] and Ranks.RULES[skillLine][tier]
    if not rule then
        return nil, "no rank rules for this profession"
    end
    if (ctx.playerLevel or 0) > 0 and ctx.playerLevel < rule.level then
        return nil, string.format("%s needs level %d", Ranks.NAMES[tier], rule.level)
    end
    local r = { skillLine = skillLine, tier = tier, name = Ranks.NAMES[tier], at = max, to = max + Ranks.POINTS,
        how = rule.how, skill = rule.skill, level = rule.level, where = Ranks.Where(rule, ctx.faction),
        quest = rule.quest, note = rule.note, price = 0, known = true, minutes = Ranks.MINUTES[rule.how] }
    r.npc, r.zone = Ranks.NpcOf(rule, ctx.faction)
    if rule.how == "trainer" then
        local cost = ctx.rankCosts and ctx.rankCosts[skillLine] and ctx.rankCosts[skillLine][tier]
        r.price, r.known = cost or 0, cost ~= nil
    elseif rule.how == "book" then
        r.itemId, r.price, r.vendorPrice = rule.item, rule.vendorPrice, rule.vendorPrice
        local key = tostring(rule.item)
        local it = ns.Market.View(ctx.fields, ctx.houses.own, key)
        if it and it.min > 0 and it.qty > 0 and it.min <= Ranks.BOOK_AH_STRETCH * rule.vendorPrice then
            r.key, r.price, r.fromAH = key, it.min, true
        end
    elseif rule.items then
        r.items = {}
        local keys = {}
        for key in pairs(rule.items) do
            keys[#keys + 1] = key
        end
        table.sort(keys, function(a, b) return tonumber(a) < tonumber(b) end)
        for _, key in ipairs(keys) do
            local units = rule.items[key]
            local price, vendor = unitPrice(ctx, key)
            if not price then
                return nil, string.format("%s's quest wants item %s, which has no price", Ranks.NAMES[tier], key)
            end
            r.items[key] = { units = units, price = price, vendor = vendor }
            r.price = r.price + units * price
        end
    end
    return r
end

--- How far profession `skillLine` can go from maximum `max`: the highest maximum reachable by
--- gaining ranks in turn, the ranks on the way (Ranks.Next), and why it stops there (nil at 300).
function Ranks.Reach(ctx, skillLine, max)
    local list = {}
    local why
    while true do
        local r
        r, why = Ranks.Next(ctx, skillLine, max)
        if not r then
            break
        end
        list[#list + 1] = r
        max = r.to
    end
    return max, list, max < Ranks.TOP and why or nil
end

--- One rank in words: "Artisan Cooking from the quest Clamlette Surprise (Dirge Quikcleave,
--- Gadgetzan inn (Tanaris))", "Expert Cooking from Expert Cookbook (your AH)", "Journeyman Alchemy
--- at your trainer". `profession` is its name, `itemName` the book's.
function Ranks.HowText(r, profession, itemName)
    local name = r.name .. (profession and (" " .. profession) or "")
    if r.how == "trainer" then
        return name .. (r.where and (" at " .. r.where) or " at your trainer")
    elseif r.how == "book" then
        local book = itemName or ("item " .. tostring(r.itemId))
        return name .. " from " .. book .. (r.fromAH and " (your AH)" or (r.where and (" (" .. r.where .. ")") or ""))
    end
    return string.format("%s from the quest %s%s", name, r.quest or "?", r.where and (" (" .. r.where .. ")") or "")
end

return Ranks
