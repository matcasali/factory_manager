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
  sensors = { water = { driver = "tank_level", tank = "tank_0", capacity = 32000, role = "output" },
              xp = { driver = "fluid_transfer", from = "xp_buf", to = "ender_0" } },
  collect = function(ctx, report)
    if (report.gauges.tank_fill or 0) > 0.5 then report.flags.half_full = true end
  end,
}
]]
SIM.boot(hub) -- what `reboot` on the hub does after an in-game edit
local tankAmount = 30000
local function tank() return { types = { "fluid_storage" }, methods = {
  tanks = function() return { { name = "minecraft:water", amount = tankAmount } } end } } end
-- XP buffer -> ender tank: pushFluid moves up to 1000 mB per call into a 16000 mB ender tank
local XP = { buf = 9000, ender = 0, cap = 16000 }
local function xpBuf() return { types = { "fluid_storage" }, methods = {
  tanks = function() return XP.buf > 0 and { { name = "mob:xp", amount = XP.buf } } or {} end,
  pushFluid = function(to, limit, name)
    if to ~= "ender_0" then error("no such target " .. tostring(to)) end
    local n = math.min(XP.buf, limit or 1000, XP.cap - XP.ender)
    XP.buf, XP.ender = XP.buf - n, XP.ender + n
    return n
  end } } end
local function ender() return { types = { "fluid_storage" }, methods = {
  tanks = function() return { { name = "mob:xp", amount = XP.ender } } end } } end
local ta = SIM.computer(6, "test/tank", { program = "disk/install.lua" })
for k, v in pairs(hub.files) do if k:sub(1, 5) == "disk/" then ta.files[k] = v end end
ta.args, ta.nextProgram = { "agent" }, "/startup.lua"
ta.peripherals = { back = modem(), tank_0 = tank(), xp_buf = xpBuf(), ender_0 = ender() }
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
check(XP.buf == 0 and XP.ender == 9000 and (tm.counters["fluid:mob:xp"] or 0) == 9000, "fluid_transfer moved and counted all XP (" .. tostring(tm.counters["fluid:mob:xp"]) .. ")")
XP.buf, XP.ender = 3000, 16000
SIM.run(15)
fl = {}
for _, f in ipairs(tm.flags or {}) do fl[f] = true end
check(fl.transfer_blocked and tm.counters["fluid:mob:xp"] == 9000, "transfer_blocked when the ender tank is full")

local tr = SIM.computer(41, nil, { program = "/fm/code/agent/try.lua" })
for k, v in pairs(hub.files) do if k:sub(1, 8) == "fm/code/" then tr.files[k] = v end end
tr.args = { "tank_level", "tank=tank_0", "capacity=32000" }
tr.peripherals = { tank_0 = tank() }
SIM.boot(tr)
SIM.run(10)
local trOut = table.concat(tr.out, "\n")
print("  " .. trOut:gsub("\n", "\n  "))
check(trOut:find("gauge   tank_fill = 0.984") and trOut:find("flag    output_full"), "try tool runs a driver by hand")

XP.buf, XP.ender = 2500, 0
tr.args = { "fluid_transfer", "from=xp_buf", "to=ender_0", "limit=500" }
tr.peripherals = { xp_buf = xpBuf(), ender_0 = ender() }
tr.out = {}
SIM.boot(tr)
SIM.run(10)
trOut = table.concat(tr.out, "\n")
check(trOut:find("counter fluid:mob:xp = 1.50k", 1, true) and trOut:find("gauge   fluid_moved = 500"), "try tool runs fluid_transfer with a limit")

print("== two farms sharing one barrel: whitelist and blacklist")
hub.files["fm/code/profiles/mob/blaze.lua"] = [[
return { extends = "default", discover = false, switch = false,
  sensors = { loot = { driver = "me_import", from = "minecraft:barrel_9", bridge = "me_bridge_9", items = { "minecraft:blaze_*" } } } }
]]
hub.files["fm/code/profiles/mob/general.lua"] = [[
return { extends = "default", discover = false, switch = false,
  sensors = { loot = { driver = "me_import", from = "minecraft:barrel_9", bridge = "me_bridge_9", exclude = { "minecraft:blaze_*" } } } }
]]
SIM.boot(hub)
local SHARED = { slots = {}, size = 27 }
local function addLoot(name, n) for s = 1, SHARED.size do if not SHARED.slots[s] then SHARED.slots[s] = { name = name, count = n }; return end end end
local sharedBarrel = { types = { "minecraft:barrel", "inventory" }, methods = {
  list = function() local o = {}; for s, it in pairs(SHARED.slots) do o[s] = { name = it.name, count = it.count } end; return o end,
  size = function() return SHARED.size end } }
local ME2 = {}
local sharedBridge = { types = { "me_bridge" }, methods = {
  isOnline = function() return true end, getCraftingCPUs = function() return {} end, getCells = function() return {} end,
  importItem = function(target, filter)
    if target ~= "minecraft:barrel_9" then error("no target " .. tostring(target)) end
    local moved = 0
    for s, it in pairs(SHARED.slots) do if it.name == filter.name then moved = moved + it.count; SHARED.slots[s] = nil end end
    ME2[filter.name] = (ME2[filter.name] or 0) + moved
    return moved
  end } }
local farms = {}
for i, lbl in ipairs({ "mob/blaze", "mob/general" }) do
  local c = SIM.computer(6 + i * 10, lbl, { program = "disk/install.lua" })
  for k, v in pairs(hub.files) do if k:sub(1, 5) == "disk/" then c.files[k] = v end end
  c.args, c.nextProgram = { "agent" }, "/startup.lua"
  c.peripherals = { back = modem(), ["minecraft:barrel_9"] = sharedBarrel, me_bridge_9 = sharedBridge }
  farms[lbl] = c
  SIM.boot(c)
end
SIM.run(40)
addLoot("minecraft:blaze_rod", 10); addLoot("minecraft:bone", 20); addLoot("minecraft:rotten_flesh", 7); addLoot("minecraft:bone", 5)
SIM.run(15)
local Rg = SIM.mod(hub, "hub.registry")
local bz, gn = Rg.get("mob/blaze"), Rg.get("mob/general")
check(bz and gn, "both farm agents registered")
check(bz.counters["item:minecraft:blaze_rod"] == 10 and not bz.counters["item:minecraft:bone"], "blaze farm counts only blaze items")
check(gn.counters["item:minecraft:bone"] == 25 and gn.counters["item:minecraft:rotten_flesh"] == 7
  and not gn.counters["item:minecraft:blaze_rod"], "general farm counts everything except blaze items")
check(next(SHARED.slots) == nil and ME2["minecraft:blaze_rod"] == 10, "barrel emptied into ME")
local bad = {}
for _, m in ipairs({ bz, gn }) do for _, f in ipairs(m.flags or {}) do bad[#bad + 1] = m.label .. ":" .. f end end
check(#bad == 0, "no false export_blocked from the other farm's items (" .. table.concat(bad, " ") .. ")")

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
