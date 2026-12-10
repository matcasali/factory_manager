-- Bundle install test: a blank hub gets only dist/fm_bundle.lua; an agent netboots from it;
-- a second bundle with a changed profile acts as an update.
dofile(arg[3] .. "/sim.lua")
local ROOT = arg[1] .. "/.."

local passed, failed = 0, 0
local function check(cond, what)
  if cond then passed = passed + 1; print("  ok   " .. what) else failed = failed + 1; print("  FAIL " .. what) end
end

local bundle = __readfile(ROOT .. "/dist/fm_bundle.lua")
assert(bundle, "run python tools/bundle.py first")

local function modem() return { types = { "modem" }, mainThread = false, methods = { isWireless = function() return true end } } end
local ME = {}
local function barrel()
  local inv = { slots = {}, size = 27 }
  return { types = { "minecraft:barrel", "inventory" }, inv = inv, methods = {
    list = function() local o = {}; for s, it in pairs(inv.slots) do o[s] = { name = it.name, count = it.count } end; return o end,
    size = function() return inv.size end } }
end

local hub = SIM.computer(1, nil, { program = "fm_bundle.lua" })
hub.files["fm_bundle.lua"] = bundle
hub.nextProgram = "/startup.lua"
hub.peripherals = { top = modem(), drive_0 = { types = { "drive" }, mainThread = false, methods = {
  hasData = function() return true end, getMountPath = function() return "disk" end, setDiskLabel = function() end, isDiskPresent = function() return true end } } }

print("== install hub from bundle")
SIM.boot(hub)
SIM.run(20)
check(hub.alive and not hub.crashed, "hub running (" .. tostring(hub.crashed) .. ")")
check(hub.label == "hub", "hub labelled")
check(hub.files["fm/hub_settings.lua"] ~= nil and hub.files["startup.lua"] ~= nil, "settings and startup written")
check(hub.files["fm/config"] ~= nil, "secret generated")

print("== floppy, then an agent installed from it")
-- simulator has no keyboard: run the terminal command directly (drive calls don't yield here)
print("  " .. table.concat(SIM.mod(hub, "hub.commands").exec("floppy", { src = "terminal" }), "\n  "))
check(hub.files["disk/install.lua"] ~= nil, "floppy written")
if not hub.files["disk/install.lua"] then print(hub.files["fm/log.txt"]); for k in pairs(hub.files) do if not k:find("^fm/code") then print("  file", k) end end end

local agent = SIM.computer(5, "metals/test_line", { program = "disk/install.lua" })
for k, v in pairs(hub.files) do if k:sub(1, 5) == "disk/" then agent.files[k] = v end end
agent.args, agent.nextProgram = { "agent" }, "/startup.lua"
local b = barrel()
agent.peripherals = { back = modem(), ["minecraft:barrel_0"] = b }
SIM.boot(agent)
SIM.run(40)
check(agent.alive and agent.files["fm/code/.version"], "agent netbooted from the bundle-installed hub")
local v1 = agent.files["fm/code/.version"]

print("== pocket computer placed in the hub's drive")
local pocket = SIM.computer(20, "factory installer", { program = "install.lua" })
for k, v in pairs(hub.files) do if k:sub(1, 5) == "disk/" then pocket.files[k:sub(6)] = v end end
pocket.args, pocket.nextProgram = { "view", "pocket" }, "/startup.lua"
pocket.peripherals = { back = modem() }
SIM.boot(pocket)
SIM.run(30)
check(pocket.alive and not pocket.crashed and pocket.files["fm/code/views/pocket.lua"] ~= nil, "pocket installed from its own drive mount and netbooted")
check(not pocket.files["install.lua"] and not pocket.files["fm/secret"], "installer copy and loose secret removed")
check(pocket.label == nil, "floppy label removed from the pocket")

print("== update with a second bundle")
local bundle2 = bundle:gsub("priority = 50,         %-%- load shedding", "priority = 51,         -- load shedding", 1)
check(bundle2 ~= bundle, "made a changed bundle")
hub.files["fm_bundle.lua"] = bundle2
hub.program, hub.nextProgram = "fm_bundle.lua", "/startup.lua"
local boots = agent.boots
SIM.boot(hub) -- user pressed Ctrl+T twice and ran fm_bundle
SIM.run(60)
check(hub.alive and not hub.crashed, "hub back up after update (" .. tostring(hub.crashed) .. ")")
check(hub.files["fm/code.old/hub/main.lua"] ~= nil, "old code kept")
check(agent.boots > boots and agent.files["fm/code/.version"] ~= v1, "agent fetched the new version")
check((agent.files["fm/code/profiles/default.lua"] or ""):find("priority = 51"), "agent has the changed profile")
check(agent.alive and not agent.crashed, "agent running after update")

print(("RESULT: %d passed, %d failed"):format(passed, failed))
