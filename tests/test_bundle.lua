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

print("== custom profile edited on the hub, tank_level driver, try tool")
hub.files["fm/code/profiles/test/tank.lua"] = [[
return {
  extends = "default",
  discover = false,
  switch = false,
  sensors = { water = { driver = "tank_level", tank = "tank_0", capacity = 32000, role = "output" } },
  collect = function(ctx, report)
    if (report.gauges.tank_fill or 0) > 0.5 then report.flags.half_full = true end
  end,
}
]]
SIM.boot(hub) -- what `reboot` on the hub does after an in-game edit
local tankAmount = 30000
local function tank() return { types = { "fluid_storage" }, methods = {
  tanks = function() return { { name = "minecraft:water", amount = tankAmount } } end } } end
local ta = SIM.computer(6, "test/tank", { program = "disk/install.lua" })
for k, v in pairs(hub.files) do if k:sub(1, 5) == "disk/" then ta.files[k] = v end end
ta.args, ta.nextProgram = { "agent" }, "/startup.lua"
ta.peripherals = { back = modem(), tank_0 = tank() }
SIM.boot(ta)
SIM.run(40)
local tm = SIM.mod(hub, "hub.registry").get("test/tank")
local fl = {}
for _, f in ipairs(tm and tm.flags or {}) do fl[f] = true end
check(tm and tm.profile == "test/tank", "agent loaded the profile added on the hub (" .. tostring(tm and tm.profile) .. ")")
check(tm and math.abs((tm.gauges.tank_fill or 0) - 30000 / 32000) < 1e-6, "tank_level reports the fill")
check(fl.half_full and not fl.output_full, "collect hook flag set, output_full not yet")
tankAmount = 31500
SIM.run(15)
fl = {}
for _, f in ipairs(tm.flags or {}) do fl[f] = true end
check(fl.output_full, "output_full above 95%")

local tr = SIM.computer(41, nil, { program = "/fm/code/agent/try.lua" })
for k, v in pairs(hub.files) do if k:sub(1, 8) == "fm/code/" then tr.files[k] = v end end
tr.args = { "tank_level", "tank=tank_0", "capacity=32000" }
tr.peripherals = { tank_0 = tank() }
SIM.boot(tr)
SIM.run(10)
local trOut = table.concat(tr.out, "\n")
print("  " .. trOut:gsub("\n", "\n  "))
check(trOut:find("gauge   tank_fill = 0.984") and trOut:find("flag    output_full"), "try tool runs a driver by hand")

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
