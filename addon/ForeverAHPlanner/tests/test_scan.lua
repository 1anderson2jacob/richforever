-- Tests for Planner/Scan.lua: the collector's figures from scanned auctions, the saved
-- encoding, and the overlay on the data file's house.

return function(t)
    local function A(key, unit, qty)
        return { key = key, unit = unit, qty = qty }
    end

    t.it("computes quantiles and market value as the collector does", function()
        local ns = t.fresh()
        local S = ns.Scan
        local pts = { { unit = 10, qty = 1 }, { unit = 20, qty = 8 }, { unit = 30, qty = 1 } }
        t.eq(S.WeightedQuantile(pts, 0.1), 10)
        t.eq(S.WeightedQuantile(pts, 0.5), 20)
        t.eq(S.WeightedQuantile(pts, 1), 30)
        t.eq(S.WeightedQuantile({}, 0.5), nil)
        -- 20 units near 100, then a wall at 500 (packages/collector/test/ingest.test.ts).
        t.eq(S.MarketValue({ { unit = 95, qty = 5 }, { unit = 100, qty = 10 }, { unit = 105, qty = 5 },
            { unit = 500, qty = 80 } }), 100)
        local troll = { { unit = 1, qty = 1 } }
        for i = 0, 19 do
            troll[#troll + 1] = { unit = 100 + i, qty = 5 }
        end
        t.truthy(S.MarketValue(troll) >= 100, "one troll listing doesn't drag it down")
    end)

    t.it("aggregates scanned auctions per item key; bid-only auctions list nothing", function()
        local ns = t.fresh()
        local items, count = ns.Scan.Aggregate({ A("5", 30, 10), A("5", 20, 10), A("5", 0, 1), A("6", 7, 1),
            A("7", 0, 3) })
        t.eq(count, 3)
        t.eq(items["5"], { min = 20, qty = 20, p10 = 20, p25 = 20, mv = 20 })
        t.eq(items["6"], { min = 7, qty = 1, p10 = 7, p25 = 7, mv = 7 })
        t.eq(items["7"], { min = 0, qty = 0, p10 = 0, p25 = 0, mv = 0 })
        t.eq(ns.Scan.UnitPrice(1000, 3), 333)
        t.eq(ns.Scan.UnitPrice(1001, 2), 501) -- rounds half up, like Math.round
        t.eq(ns.Scan.UnitPrice(0, 5), 0)
    end)

    t.it("keys auctions from their links like the collector", function()
        local ns = t.fresh()
        local S = ns.Scan
        t.eq(S.KeyFromLink("|cffffffff|Hitem:4338::::::::60:::::::::|h[Mageweave Cloth]|h|r", 4338), "4338")
        t.eq(S.KeyFromLink("|cff1eff00|Hitem:4561::::::::44:1484:::2:12721:3::::::|h[Scalping Tomahawk]|h|r", 4561),
            "4561:3.12721")
        t.eq(S.KeyFromLink("|cff0070dd|Hbattlepet:39:1:3:152:13:10:0000000000000000|h[Mechanical Squirrel]|h|r",
            82800), "82800:p39")
        t.eq(S.KeyFromLink(nil, 4338), nil)
    end)

    t.it("saves a scan as one string and reads it back", function()
        local ns = t.fresh()
        local items = {
            ["4338"] = { min = 500, qty = 50, p10 = 520, p25 = 550, mv = 540 },
            ["19019:1.6654"] = { min = 1, qty = 1, p10 = 1, p25 = 1, mv = 1 },
            ["82800:p39"] = { min = 0, qty = 0, p10 = 0, p25 = 0, mv = 0 },
        }
        local text = ns.Scan.Encode(items)
        t.eq(type(text), "string")
        t.eq(ns.Scan.Decode(text), items)
        t.eq(ns.Scan.Decode(nil), {})
    end)

    t.it("saves prices past 32 bits, which the client's %d refuses", function()
        local ns = t.fresh()
        local max = 99999999999 -- 9,999,999g 99s 99c, the highest buyout the AH takes
        local items = { ["4338"] = { min = 500, qty = 2, p10 = 500, p25 = max, mv = max } }
        local format = string.format
        string.format = function(fmt, ...) -- luacheck: ignore 122
            if string.find(fmt, "%d", 1, true) then
                for i = 1, select("#", ...) do
                    local v = select(i, ...)
                    if type(v) == "number" and math.abs(v) >= 2 ^ 31 then
                        error("integer overflow attempting to store " .. v)
                    end
                end
            end
            return format(fmt, ...)
        end
        local ok, text = pcall(ns.Scan.Encode, items)
        string.format = format -- luacheck: ignore 122
        t.eq(ok, true, tostring(text))
        t.eq(text, "4338=500,2,500,99999999999,99999999999\n")
        t.eq(ns.Scan.Decode(text), items)
    end)

    t.it("lays a scan over the data file's house: listings from the scan, sales from the file", function()
        local ns, data = t.fresh()
        local house = data.houses["normal-alliance"]
        local fields = ns.DataFile.FieldIndex(data)
        local scanned = ns.Scan.Overlay(data.itemFields, house, {
            ["4338"] = { min = 500, qty = 50, p10 = 520, p25 = 550, mv = 1400 },
            ["99999"] = { min = 10, qty = 5, p10 = 10, p25 = 10, mv = 12 },
            ["77"] = { min = 0, qty = 0, p10 = 0, p25 = 0, mv = 0 }, -- bids only, not in the file
        }, 1764470000)
        local file = ns.Market.View(fields, house, "4338")
        local cloth = ns.Market.View(fields, scanned, "4338")
        t.eq({ cloth.min, cloth.qty, cloth.p10, cloth.p25, cloth.mv }, { 500, 50, 520, 550, 1400 })
        t.eq({ cloth.soldPerDay, cloth.sellThru, cloth.vol, cloth.conf }, { file.soldPerDay, file.sellThru, file.vol,
            file.conf })
        t.eq(cloth.value, 1400, "the lower of the scan's market value and the file's mvMed (1500)")
        local linen = ns.Market.View(fields, scanned, "2589") -- not seen: sold out since the snapshot
        t.eq({ linen.min, linen.qty, linen.p10, linen.p25, linen.mv }, { 0, 0, 0, 0, 28 })
        local new = ns.Market.View(fields, scanned, "99999")
        t.eq({ new.min, new.qty, new.mv, new.value, new.soldPerDay }, { 10, 5, 12, 12, 0 })
        t.eq(scanned.items["77"], nil)
        t.eq({ scanned.id, scanned.cut, scanned.scannedAt }, { 111, 0.05, 1764470000 })
        t.eq(house.items["4338"][2], 600, "the file's row is untouched")
    end)
end
