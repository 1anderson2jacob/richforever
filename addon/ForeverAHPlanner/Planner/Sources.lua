-- Recipe sources (data file minor 4, from AKForeverRecipes via the collector): where a recipe is
-- learned, and the words for it (the plan window's tooltips, /fahp source). Plans use the
-- trainers and vendors (Candidates.LearnSources); quests and drops are information only (the
-- user, 11 Dec 2026). Prices are list prices: a reputation discount depends on the NPC's city
-- (13 of 33 recorded trainer costs were 90% of the list price, 20 matched it), so a price seen
-- in game wins where there is one. Pure Lua 5.1.

local _, ns = ...

local Sources = {}
ns.Sources = Sources

Sources.SIDES = { Alliance = "A", Horde = "H" }
Sources.STANDINGS = { [0] = "Hated", "Hostile", "Unfriendly", "Neutral", "Friendly", "Honored", "Revered", "Exalted" }
Sources.MAX_LINES = 12 -- per kind of source in a description

--- A recipe's sources ({ learn, trainer, cost, vendors, ... }, data file `recipeSources`), or nil.
function Sources.Get(data, spellId)
    return data and data.recipeSources and data.recipeSources[tostring(spellId)]
end

--- Whether an NPC entry ({ side }) serves `side` ("A" / "H"; nil: unknown, every entry does).
function Sources.ForSide(e, side)
    return not e.side or not side or e.side == side
end

--- Whether the reputation a source asks (`s.rep`: { faction id, name, standing }) is met by
--- `standings` ({ [faction id] = standing, the same count: 0 Hated .. 7 Exalted }). Unknown
--- standing: not met.
function Sources.RepMet(s, standings)
    if not s.rep then
        return true
    end
    local have = standings and standings[s.rep[1]]
    return have ~= nil and have >= s.rep[3]
end

--- "Timbermaw Hold - Honored"
function Sources.RepText(rep)
    return string.format("%s - %s", rep[2], Sources.STANDINGS[rep[3]] or ("standing " .. rep[3]))
end

local function sideText(e)
    return e.side == "A" and " (Alliance)" or e.side == "H" and " (Horde)" or ""
end

local function npcText(e)
    return e.npc .. (e.zone and (", " .. e.zone) or "") .. sideText(e)
end

--- A recipe's sources as lines of plain text, `money(copper)` formatting prices; `side` ("A" /
--- "H") puts your faction's NPCs first and leaves the other's out. Plans use trainers and
--- vendors; quests and drops are listed for information. Empty when the data file has none.
function Sources.Describe(s, side, money)
    local lines = {}
    if not s then
        return lines
    end
    local function add(text)
        lines[#lines + 1] = text
    end
    local flags = {}
    if s.classic then
        flags[#flags + 1] = "Classic's source, not yet confirmed for Forever"
    end
    if s.new then
        flags[#flags + 1] = "new in Forever"
    end
    add(string.format("Learned at skill %d%s.", s.learn, #flags > 0 and (" (" .. table.concat(flags, "; ") .. ")") or ""))
    if s.auto then
        add("Comes with the profession's skill by itself.")
    end
    if s.spec then
        add("Needs the " .. s.spec .. " specialization.")
    end
    if s.rep then
        add("Needs " .. Sources.RepText(s.rep) .. ".")
    end
    local price = s.cost and (" for " .. money(s.cost)) or ""
    if s.teachers then
        local n = 0
        for _, t in ipairs(s.teachers) do
            if Sources.ForSide(t, side) and n < Sources.MAX_LINES then
                n = n + 1
                add("Trainer: " .. npcText(t) .. (t.faction and (" (" .. t.faction .. ")") or "") .. price .. ".")
            end
        end
    elseif s.trainer then
        add("Trainer: any trainer of the profession" .. price .. (s.unsure and " (a guess: no trainer's list shows it yet)" or "")
            .. ".")
    end
    local shown, more = 0, 0
    for _, v in ipairs(s.vendors or {}) do
        if Sources.ForSide(v, side) then
            if shown < Sources.MAX_LINES then
                shown = shown + 1
                add("Vendor: " .. npcText(v) .. (v.price and (", " .. money(v.price)) or "")
                    .. (v.limited and ", limited stock" or "") .. ".")
            else
                more = more + 1
            end
        end
    end
    if more > 0 then
        add(string.format("... and %d more vendors.", more))
    end
    if s.favor then
        add(string.format("Vendor: %d Merchant's Favor.", s.favor))
    end
    if s.trainersSell then
        add(string.format("Sold by %d of the profession's trainers.", s.trainersSell))
    end
    for _, q in ipairs(s.quests or {}) do
        if Sources.ForSide(q, side) then
            add("Quest: " .. q.name .. (q.zone and (", " .. q.zone) or "") .. (q.level and (", level " .. q.level) or "")
                .. sideText(q) .. ".")
        end
    end
    if s.byQuest and not s.quests then
        add("Quest: a quest teaches it (which one isn't known).")
    end
    -- Drops, likeliest first.
    local drops = {}
    for _, d in ipairs(s.drops or {}) do
        drops[#drops + 1] = d
    end
    table.sort(drops, function(a, b) return (a.chance or 0) > (b.chance or 0) end)
    for i = 1, math.min(#drops, Sources.MAX_LINES) do
        local d = drops[i]
        add("Drop: " .. (d.fished and "fishing" or d.npc) .. (d.zone and (", " .. d.zone) or "")
            .. (d.chance and string.format(", %s%%", d.chance) or "") .. (d.object and " (a chest)" or "") .. ".")
    end
    if #drops > Sources.MAX_LINES then
        add(string.format("... and %d more drops.", #drops - Sources.MAX_LINES))
    end
    if s.world then
        add(string.format("World drop from creatures of level %d-%d.", s.world[1], s.world[2]))
    end
    if s.bop then
        add("Its recipe item binds when picked up.")
    end
    return lines
end

return Sources
