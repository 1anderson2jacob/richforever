-- Shared look for plan steps: one color per action (Buy, Post, Sell, Go), and one way of
-- writing a step, used by the plan window, the step panel and chat.

local _, ns = ...
local Compat, DataFile = ns.Compat, ns.DataFile

local Style = {}
ns.Style = Style

Style.ACTION_COLORS = {
    buy = "ff5bc0ff", -- sky blue
    post = "ffffa94d", -- orange
    vendor = "ffd98cff", -- violet
    travel = "ff7cfc9a", -- mint green
}
Style.ACTION_WORDS = { buy = "Buy", post = "Post", vendor = "Sell", travel = "Go" }

-- Coin amounts ("1g 24s 4c") in their coin's color: gold, silver, copper. Gray subtext keeps
-- plain amounts (a color code inside it would end the gray early).
Style.COIN_COLORS = { g = "ffffd700", s = "ffc7c7cf", c = "ffeda55f" }

local plainMoney = DataFile.FormatMoney

--- Color each coin amount of a formatted amount ("1g", "24s", "4c").
function Style.Coins(text)
    return (string.gsub(text, "(%d+)([gsc])", function(digits, unit)
        return "|c" .. Style.COIN_COLORS[unit] .. digits .. unit .. "|r"
    end))
end

--- Copper as "1g 24s 4c", each coin amount in its color.
function Style.Money(copper)
    return Style.Coins(DataFile.FormatMoney(copper))
end

--- Copper as "1g 24s" (two largest units), each coin amount in its color.
function Style.MoneyShort(copper)
    return Style.Coins(DataFile.FormatMoneyShort(copper))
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

--- A trip step's text: "Go to the Alliance AH" (where the plan starts), "Go to a Blackwater AH",
--- "Go back to the Alliance AH".
function Style.TravelText(step)
    if step.where == "neutral" then
        return Style.Action("travel") .. " to a Blackwater AH"
    elseif step.start then
        return Style.Action("travel") .. " to the " .. Style.PlaceName(step.where)
    end
    return Style.Action("travel") .. " back to the " .. Style.PlaceName(step.where)
end

--- One step as text, its action word colored. opts.links: item links instead of names (chat
--- and the step panel); opts.travelMinutes: the planned round trip, shown on the trip step.
function Style.StepText(step, opts)
    opts = opts or {}
    local item = step.itemId and Style.ItemText(step.itemId, opts.links)
    if step.type == "buy" then
        local about = step.avgBuy and (", about " .. plainMoney(step.avgBuy) .. " each") or ""
        return string.format("%s up to %d x %s at %s or less  %s", Style.Action("buy"), step.qty, item,
            money(step.price), Style.Gray("(" .. Style.PlaceName(step.where) .. about .. ")"))
    elseif step.type == "post" then
        return string.format("%s %d x %s at %s for %d h  %s", Style.Action("post"), step.qty, item, money(step.price),
            step.hours or 24, Style.Gray("(" .. Style.PlaceName(step.where) .. ", not below "
                .. plainMoney(step.minPrice or 0) .. ")"))
    elseif step.type == "vendor" then
        return string.format("%s %d x %s to a vendor for %s each", Style.Action("vendor"), step.qty, item,
            money(step.price))
    elseif step.type == "travel" and step.where == "neutral" then
        local trip = opts.travelMinutes
            and string.format("; round trip planned at %d min, /fahp set travel", opts.travelMinutes) or ""
        return Style.TravelText(step) .. "  " .. Style.Gray("(Booty Bay, Gadgetzan or Everlook" .. trip .. ")")
    elseif step.type == "travel" then
        return Style.TravelText(step)
    end
    return step.type
end

return Style
