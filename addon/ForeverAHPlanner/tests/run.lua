-- Minimal test runner for the addon's pure-Lua modules. Run from the addon folder:
--   lua5.1 tests/run.lua      (or luajit tests/run.lua)
-- Each test file returns a function(t) that registers cases with t.it(name, fn).

local ADDON = "ForeverAHPlanner"

--- Load an addon file the way WoW does: with (addonName, namespace) as varargs.
local function loadAddonFile(path, ns)
    local chunk, err = loadfile(path)
    if not chunk then
        error(err)
    end
    chunk(ADDON, ns)
end

local passed, failed = 0, 0

local function deepEqual(a, b)
    if type(a) ~= type(b) then
        return false
    end
    if type(a) ~= "table" then
        return a == b
    end
    for k, v in pairs(a) do
        if not deepEqual(v, b[k]) then
            return false
        end
    end
    for k in pairs(b) do
        if a[k] == nil then
            return false
        end
    end
    return true
end

local function show(v)
    if type(v) ~= "table" then
        return tostring(v)
    end
    local parts = {}
    for k, x in pairs(v) do
        parts[#parts + 1] = tostring(k) .. "=" .. show(x)
    end
    table.sort(parts)
    return "{" .. table.concat(parts, ", ") .. "}"
end

local t = {}

function t.eq(actual, expected, msg)
    if not deepEqual(actual, expected) then
        error(string.format("%sexpected %s, got %s", msg and (msg .. ": ") or "", show(expected), show(actual)), 2)
    end
end

function t.near(actual, expected, tolerance, msg)
    if type(actual) ~= "number" or math.abs(actual - expected) > tolerance then
        error(string.format("%sexpected %s +/- %s, got %s", msg and (msg .. ": ") or "", tostring(expected),
            tostring(tolerance), tostring(actual)), 2)
    end
end

function t.truthy(v, msg)
    if not v then
        error(msg or "expected a truthy value", 2)
    end
end

function t.it(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. "\n     " .. tostring(err))
    end
end

t.loadAddonFile = loadAddonFile

--- Fresh namespace with the pure modules loaded, plus the sample data file.
function t.fresh()
    local ns = {}
    loadAddonFile("Core/DataFile.lua", ns)
    loadAddonFile("Planner/Market.lua", ns)
    loadAddonFile("Planner/Candidates.lua", ns)
    loadAddonFile("Planner/Plans.lua", ns)
    loadAddonFile("Planner/Travel.lua", ns)
    loadAddonFile("Planner/Live.lua", ns)
    loadAddonFile("Planner/Scan.lua", ns)
    loadAddonFile("Planner/Run.lua", ns)
    loadAddonFile("Planner/Holdings.lua", ns)
    loadAddonFile("Planner/Ranks.lua", ns)
    loadAddonFile("Planner/Leveling.lua", ns)
    loadAddonFile("Planner/Sources.lua", ns)
    FAHP_Data = nil
    dofile("tests/fixtures/ForeverAHData.lua")
    return ns, FAHP_Data
end

local files = { "tests/test_datafile.lua", "tests/test_market.lua", "tests/test_planner.lua", "tests/test_live.lua",
    "tests/test_scan.lua", "tests/test_holdings.lua", "tests/test_crafting.lua", "tests/test_travel.lua",
    "tests/test_sources.lua", "tests/test_ui_smoke.lua" }
for _, f in ipairs(files) do
    local register = dofile(f)
    register(t)
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
