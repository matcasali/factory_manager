-- Bundle install test: a blank hub gets only dist/fm_bundle.lua; an agent netboots from it;
-- a second bundle with a changed profile acts as an update.
dofile(arg[3] .. "/sim.lua")
local ROOT = arg[1] .. "/.."

local OUT = arg[2] .. "/"
local function writeOut(name, s)
  if not __writefile(OUT .. name, s) then print("could not write " .. name) end
end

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
pocket.recordTerm, pocket.termW, pocket.termH = true, 26, 20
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

print("== fluid_transfer picks its own route")
-- a tank with tanks() but no pushFluid: the destination pulls instead
local SRC, DST = { name = "mob:xp", amount = 4000 }, { name = "mob:xp", amount = 0 }
local pulled = {}
local plainTank = { types = { "fluid_storage" }, methods = {
  tanks = function() return SRC.amount > 0 and { { name = SRC.name, amount = SRC.amount } } or {} end } }
local enderPull = { types = { "fluid_storage" }, methods = {
  tanks = function() return { { name = "mob:xp", amount = DST.amount } } end,
  pullFluid = function(from, limit, name)
    if from ~= "tank_a" then error("no such source " .. tostring(from)) end
    local n = math.min(SRC.amount, limit or math.huge, 16000 - DST.amount)
    SRC.amount, DST.amount = SRC.amount - n, DST.amount + n
    pulled[#pulled + 1] = n
    return n
  end } }
tr.args = { "fluid_transfer", "from=tank_a", "to=ender_9" }
tr.peripherals = { tank_a = plainTank, ender_9 = enderPull }
tr.out = {}
SIM.boot(tr)
SIM.run(10)
trOut = table.concat(tr.out, "\n")
check(trOut:find("counter fluid:mob:xp = 4.00k", 1, true) and SRC.amount == 0 and DST.amount == 4000 and #pulled > 0,
  "source can't push: the destination pulls (" .. trOut:gsub("\n", " | "):sub(1, 200) .. ")")

-- Mekanism tank: CC only gets a read-only view, so fluid_transfer refuses with a clear
-- message, and never touches the ME Bridge even when one is there
local function mekTankOf(st, cap)
  return { types = { "advancedFluidTank" }, methods = {
    getStored = function() return { name = st.amount > 0 and st.name or "minecraft:empty", amount = st.amount } end,
    getCapacity = function() return cap end } }
end
local bridgeCalls = 0
local bridgeM = { types = { "me_bridge" }, methods = {
  isOnline = function() return true end,
  importFluid = function() bridgeCalls = bridgeCalls + 1; return 0 end,
  exportFluid = function() bridgeCalls = bridgeCalls + 1; return 0 end } }
tr.args = { "fluid_transfer", "from=advancedFluidTank_0", "to=ender_9" }
tr.peripherals = { advancedFluidTank_0 = mekTankOf({ name = "mob:xp", amount = 3000 }, 64000), ender_9 = enderPull, me_bridge_5 = bridgeM }
tr.out = {}
SIM.boot(tr)
SIM.run(4)
trOut = table.concat(tr.out, "\n")
check(trOut:find("is a Mekanism tank", 1, true) ~= nil and bridgeCalls == 0,
  "Mekanism tank: clear message, no ME Bridge used (" .. trOut:gsub("\n", " | "):sub(1, 160) .. ")")

-- energy detector on a load that draws in bursts: 1000 FE every 4th tick (250 FE/t on
-- average). One reading per report always lands on the same tick of the pattern; the
-- per-tick samples average it out.
local burstDet = { types = { "energy_detector" }, mainThread = false, methods = { -- AP: plain @LuaFunction
  getTransferRate = function() return math.floor(SIM.now / 50) % 4 == 0 and 1000 or 0 end,
  getTransferRateLimit = function() return 2147483647 end,
  setTransferRateLimit = function() end } }
tr.args = { "energy_detector", "detector=energy_detector_9" }
tr.peripherals = { energy_detector_9 = burstDet }
tr.out = {}
SIM.boot(tr)
SIM.run(8)
trOut = table.concat(tr.out, "\n")
local lastRate
for v in trOut:gmatch("gauge%s+fe_out_rate = ([%d%.]+)") do lastRate = tonumber(v) end
check(lastRate and math.abs(lastRate - 250) < 25,
  "bursty load: FE/t is the average over every tick (" .. tostring(lastRate) .. "; " .. trOut:gsub("\n", " | "):sub(1, 200) .. ")")

-- an elite Mekanism tank gives at most 16000 mB per call: keep asking in one report
local LV = { name = "minecraft:lava", amount = 100000 }
local lavaCalls = 0
local rateBridge = { types = { "me_bridge" }, methods = {
  isOnline = function() return true end, getCraftingCPUs = function() return {} end, getCells = function() return {} end,
  importItem = function() return 0 end,
  importFluid = function(target, f)
    lavaCalls = lavaCalls + 1
    if target ~= "eliteFluidTank_0" or f.name ~= LV.name then return 0 end
    local n = math.min(LV.amount, 16000); LV.amount = LV.amount - n; return n
  end } }
tr.args = { "me_import", "fluid_from=eliteFluidTank_0" }
tr.peripherals = { eliteFluidTank_0 = mekTankOf(LV, 128000), me_bridge_6 = rateBridge }
tr.out = {}
SIM.boot(tr)
SIM.run(3)
trOut = table.concat(tr.out, "\n")
check(trOut:find("counter fluid:minecraft:lava = 100k", 1, true) ~= nil and LV.amount == 0 and lavaCalls <= 8,
  "a tank capped per call is emptied in one report (" .. lavaCalls .. " calls; " .. trOut:gsub("\n", " | "):sub(1, 120) .. ")")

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

print("== nested groups: totals and sensors credited to a group")
hub.files["fm/code/profiles/mob/dreadful/fire.lua"] = [[
return { extends = "default", discover = false, switch = false,
  sensors = {
    power = { driver = "energy_detector", detector = "det_fire" },
    xp = { driver = "fluid_transfer", from = "xp_buf2", to = "ender_2", group = "mob/dreadful" },
    mainline = { driver = "energy_detector", detector = "det_main", group = "mob" },
  } }
]]
hub.files["fm/code/profiles/mob/dreadful/ash.lua"] = [[
return { extends = "default", discover = false, switch = false,
  sensors = { power = { driver = "energy_detector", detector = "det_ash" } } }
]]
SIM.boot(hub)
local function det(flow)
  local d = { flow = flow, limit = 1e6 }
  return { types = { "energy_detector" }, d = d, methods = {
    getTransferRate = function() return d.flow end, getTransferRateLimit = function() return d.limit end,
    setTransferRateLimit = function(n) d.limit = n end } }
end
local XP2 = { buf = 0, ender = 0 }
local xp2 = { types = { "fluid_storage" }, methods = {
  tanks = function() return XP2.buf > 0 and { { name = "mob:xp", amount = XP2.buf } } or {} end,
  pushFluid = function(to, limit, name)
    local n = math.min(XP2.buf, limit or 1000)
    XP2.buf, XP2.ender = XP2.buf - n, XP2.ender + n
    return n
  end } }
local ender2 = { types = { "fluid_storage" }, methods = { tanks = function() return { { name = "mob:xp", amount = XP2.ender } } end } }
local fire = SIM.computer(70, "mob/dreadful/fire", { program = "disk/install.lua" })
local ash = SIM.computer(71, "mob/dreadful/ash", { program = "disk/install.lua" })
for _, c in ipairs({ fire, ash }) do
  for k, v in pairs(hub.files) do if k:sub(1, 5) == "disk/" then c.files[k] = v end end
  c.args, c.nextProgram = { "agent" }, "/startup.lua"
end
fire.peripherals = { back = modem(), det_fire = det(100), det_main = det(400), xp_buf2 = xp2, ender_2 = ender2 }
ash.peripherals = { back = modem(), det_ash = det(50) }
SIM.boot(fire); SIM.boot(ash)
SIM.run(40)
XP2.buf = 5000
SIM.run(40)
Rg = SIM.mod(hub, "hub.registry") -- the hub restarted above
local now = SIM.mod(hub, "lib.util").now()
local T = Rg.groupTree(now)
local dr, mob = T["mob/dreadful"], T["mob"]
check(dr and mob and dr.parent == "mob" and mob.kids[1] == "mob/dreadful", "mob/dreadful nests under mob")
check(dr and dr.n == 2 and mob and mob.n == 4, "group counts include subgroups (" .. tostring(dr and dr.n) .. ", " .. tostring(mob and mob.n) .. ")")
local fm = Rg.get("mob/dreadful/fire")
check(dr and dr.own["fluid:mob:xp"] and dr.hour["fluid:mob:xp"] == 5000 and not fm.counters["fluid:mob:xp"],
  "XP is credited to mob/dreadful, not to the farm (" .. tostring(dr and dr.hour["fluid:mob:xp"]) .. ")")
check(mob and mob.hour["fluid:mob:xp"] == 5000, "subgroup totals roll up to the parent")
local fireFE, ashFE = Rg.hourTotal(fm, "fe:out"), Rg.hourTotal(Rg.get("mob/dreadful/ash"), "fe:out")
check(dr and fireFE > 0 and ashFE > 0 and dr.hour["fe:out"] == fireFE + ashFE, "group power = sum of its farms")
local mainFE = Rg.hourTotal(SIM.mod(hub, "hub.registry").gsrc("mob", "mob/dreadful/fire"), "fe:out")
check(mob and mob.own["fe:out"] and mainFE > fireFE + ashFE and mob.hour["fe:out"] == mainFE,
  "power measured for mob replaces the sum below it (" .. tostring(mob and mob.hour["fe:out"]) .. " vs " .. mainFE .. ")")
local glines = SIM.mod(hub, "hub.commands").exec("groups", { src = "terminal" })
print("  " .. table.concat(glines, "\n  "))
local gtext = table.concat(glines, "\n")
check(gtext:find("\nmob  ") ~= nil or gtext:find("^mob  ") ~= nil, "groups command lists mob")
check(gtext:find("\n  dreadful  2/2 run", 1, true) ~= nil, "groups command indents dreadful under mob")

print("== Mekanism fluid tank emptied into ME")
hub.files["fm/code/profiles/test/sludge.lua"] = [[
return { extends = "default", discover = false, switch = false,
  sensors = { sludge = { driver = "me_import", fluid_from = "basicFluidTank_0", bridge = "me_bridge_7" },
              level = { driver = "tank_level", tank = "basicFluidTank_0", role = "output" } } }
]]
SIM.boot(hub)
local MEK = { name = "industrialforegoing:sludge", amount = 0 }
local fills = {}
local mekTank = { types = { "basicFluidTank" }, methods = {
  getStored = function() fills[#fills + 1] = MEK.amount; return { name = MEK.amount > 0 and MEK.name or "minecraft:empty", amount = MEK.amount } end,
  getCapacity = function() return 32000 end } }
local ME3 = {}
local fluidBridge = { types = { "me_bridge" }, methods = {
  isOnline = function() return true end, getCraftingCPUs = function() return {} end, getCells = function() return {} end,
  importItem = function() return 0 end,
  importFluid = function(target, filter)
    if target ~= "basicFluidTank_0" or filter.name ~= MEK.name then return 0 end
    local n = MEK.amount
    MEK.amount = 0
    ME3[filter.name] = (ME3[filter.name] or 0) + n
    return n
  end } }
local sl = SIM.computer(72, "test/sludge", { program = "disk/install.lua" })
for k, v in pairs(hub.files) do if k:sub(1, 5) == "disk/" then sl.files[k] = v end end
sl.args, sl.nextProgram = { "agent" }, "/startup.lua"
sl.peripherals = { back = modem(), basicFluidTank_0 = mekTank, me_bridge_7 = fluidBridge }
SIM.boot(sl)
SIM.run(30)
MEK.amount = 16000
SIM.run(25)
local Rs = SIM.mod(hub, "hub.registry")
local sm = Rs.get("test/sludge")
check(sm and sm.counters["fluid:industrialforegoing:sludge"] == 16000 and MEK.amount == 0 and ME3[MEK.name] == 16000,
  "Mekanism tank emptied into ME and counted (" .. tostring(sm and sm.counters["fluid:industrialforegoing:sludge"]) .. ")")
local alerts = table.concat(sm and Rs.alertTexts(sm) or {}, " / ")
check(alerts == "", "no alerts on the sludge computer (" .. alerts .. ")")

print("== feeder: keeps inputs stocked and counts usage")
hub.files["fm/code/profiles/test/feed.lua"] = [[
return { extends = "default", discover = false, switch = false,
  sensors = { coal = { driver = "feeder", from = "minecraft:chest_1", to = "furnace_0", items = { ["minecraft:coal"] = 16 } },
              ore = { driver = "feeder", from = "me", to = "furnace_0", items = { ["minecraft:iron_ore"] = 8 }, bridge = "me_bridge_8" },
              water = { driver = "fluid_transfer", from = "tank_w", to = "boiler_0", used = true },
              lava = { driver = "feeder", from = "me", to = "boiler_1", fluids = { ["minecraft:lava"] = 4000 }, bridge = "me_bridge_8" },
              steam = { driver = "feeder", from = "tank_s", to = "boiler_1", fluids = { ["minecraft:steam"] = 2000 } },
              mek = { driver = "feeder", from = "me", to = "chemicalInfuser_0", fluids = "mekanism:brine", bridge = "me_bridge_8" },
              bad = { driver = "feeder", from = "me", to = "chemicalInfuser_0", fluids = { ["minecraft:water"] = 1000 }, bridge = "me_bridge_8" },
              oil = { driver = "feeder", from = "me", to = "eliteFluidTank_1", fluids = { ["thermal:crude_oil"] = 16000 }, bridge = "me_bridge_8" } } }
]]
SIM.boot(hub)
local FURN, CHEST, MEI = {}, { [1] = { name = "minecraft:coal", count = 64 }, [2] = { name = "minecraft:coal", count = 10 } }, { ["minecraft:iron_ore"] = 20 }
local function listOf(t) local o = {} for s, v in pairs(t) do if v.count > 0 then o[s] = { name = v.name, count = v.count } end end return o end
local function putIn(name, n)
  for _, v in pairs(FURN) do if v.name == name then v.count = v.count + n; return n end end
  FURN[#FURN + 1] = { name = name, count = n }
  return n
end
local chest1 = { types = { "minecraft:chest", "inventory" }, methods = {
  list = function() return listOf(CHEST) end, size = function() return 27 end,
  pushItems = function(to, slot, n)
    local s = CHEST[slot]
    if to ~= "furnace_0" or not s then return 0 end
    n = math.min(n or s.count, s.count)
    s.count = s.count - n
    return putIn(s.name, n)
  end } }
local furnace = { types = { "minecraft:furnace", "inventory" }, methods = {
  list = function() return listOf(FURN) end, size = function() return 3 end,
  pushItems = function() return 0 end, pullItems = function() return 0 end } }
local exports, fexports = 0, 0
-- fluids: ME gives at most 1000 mB per export call; boiler_1 holds lava (8000) and steam
-- (4000); the Mekanism-style machine takes up to 3000 mB of brine and shows no tanks()
local MEF = { ["minecraft:lava"] = 10000, ["mekanism:brine"] = 50000, ["thermal:crude_oil"] = 100000 }
local OIL = { name = "thermal:crude_oil", amount = 0 } -- in a Mekanism tank: getStored(), no tanks()
local B1 = { ["minecraft:lava"] = 0, ["minecraft:steam"] = 0 }
local B1CAP = { ["minecraft:lava"] = 8000, ["minecraft:steam"] = 4000 }
local MEKW = { amount = 0 }
local S = { steam = 3000 }
local itemBridge = { types = { "me_bridge" }, methods = {
  isOnline = function() return true end, getCraftingCPUs = function() return {} end, getCells = function() return {} end,
  getItem = function(f) return MEI[f.name] and { name = f.name, count = MEI[f.name] } or nil end,
  getFluid = function(f) return MEF[f.name] and { name = f.name, amount = MEF[f.name] } or nil end,
  exportFluid = function(target, f)
    fexports = fexports + 1
    local n = math.min(f.amount or math.huge, MEF[f.name] or 0, 1000)
    if target == "boiler_1" and B1CAP[f.name] then n = math.min(n, B1CAP[f.name] - B1[f.name]); B1[f.name] = B1[f.name] + n
    elseif target == "chemicalInfuser_0" and f.name == "mekanism:brine" then n = math.min(n, 3000 - MEKW.amount); MEKW.amount = MEKW.amount + n
    elseif target == "eliteFluidTank_1" and f.name == OIL.name then n = math.min(n, 128000 - OIL.amount); OIL.amount = OIL.amount + n
    else return 0 end
    MEF[f.name] = MEF[f.name] - n
    return n
  end,
  exportItem = function(target, f)
    exports = exports + 1
    if target ~= "furnace_0" then return 0 end
    local n = math.min(f.count or 64, MEI[f.name] or 0)
    MEI[f.name] = (MEI[f.name] or 0) - n
    return n > 0 and putIn(f.name, n) or 0
  end } }
local W = { src = 5000, dst = 0 }
local waterTank = { types = { "fluid_storage" }, methods = {
  tanks = function() return { { name = "minecraft:water", amount = W.src } } end,
  pushFluid = function(to, limit)
    local n = math.min(W.src, 1000); W.src = W.src - n; W.dst = W.dst + n; return n
  end } }
local boiler = { types = { "fluid_storage" }, methods = { tanks = function() return { { name = "minecraft:water", amount = W.dst } } end } }
local boiler1 = { types = { "fluid_storage" }, methods = { tanks = function()
  local o = {}
  for n, a in pairs(B1) do if a > 0 then o[#o + 1] = { name = n, amount = a } end end
  return o
end } }
local steamTank = { types = { "fluid_storage" }, methods = {
  tanks = function() return S.steam > 0 and { { name = "minecraft:steam", amount = S.steam } } or {} end,
  pushFluid = function(to, limit, name)
    if to ~= "boiler_1" or (name and name ~= "minecraft:steam") then return 0 end
    local n = math.min(limit or math.huge, S.steam, 500, B1CAP["minecraft:steam"] - B1["minecraft:steam"])
    S.steam = S.steam - n; B1["minecraft:steam"] = B1["minecraft:steam"] + n
    return n
  end } }
local infuser = { types = { "chemicalInfuser" }, methods = { getEnergy = function() return 0 end } }
local fdc = SIM.computer(73, "test/feed", { program = "disk/install.lua" })
for k, v in pairs(hub.files) do if k:sub(1, 5) == "disk/" then fdc.files[k] = v end end
fdc.args, fdc.nextProgram = { "agent" }, "/startup.lua"
fdc.peripherals = { back = modem(), ["minecraft:chest_1"] = chest1, furnace_0 = furnace, me_bridge_8 = itemBridge,
  tank_w = waterTank, boiler_0 = boiler, boiler_1 = boiler1, tank_s = steamTank, chemicalInfuser_0 = infuser,
  eliteFluidTank_1 = mekTankOf(OIL, 128000) }
SIM.boot(fdc)
SIM.run(30)
local function inFurn(name) for _, v in pairs(FURN) do if v.name == name then return v.count end end return 0 end
local Rf = SIM.mod(hub, "hub.registry")
local fm = Rf.get("test/feed")
check(inFurn("minecraft:coal") == 16 and inFurn("minecraft:iron_ore") == 8, "feeder fills up to the keep amounts ("
  .. inFurn("minecraft:coal") .. " coal, " .. inFurn("minecraft:iron_ore") .. " ore)")
check(OIL.amount == 16000, "a keep amount works on a Mekanism tank (getStored), " .. OIL.amount .. " mB")
check(B1["minecraft:lava"] == 4000 and B1["minecraft:steam"] == 2000 and MEKW.amount == 3000,
  "fluid feeder fills to keep amounts, and as much as it takes without one (lava " .. B1["minecraft:lava"]
  .. ", steam " .. B1["minecraft:steam"] .. ", machine " .. MEKW.amount .. ")")
local falerts0 = table.concat(fm and Rf.alertTexts(fm) or {}, " / ")
check(falerts0:find("doesn't show its fluid level", 1, true) ~= nil, "a keep amount on a machine without tanks() is refused (" .. falerts0 .. ")")
-- the furnace burns some, the boiler and the machine use their fluids
for _, v in pairs(FURN) do v.count = v.name == "minecraft:coal" and 6 or 5 end
B1["minecraft:lava"], B1["minecraft:steam"], MEKW.amount, OIL.amount = 1000, 0, 0, 6000
SIM.run(15)
fm = Rf.get("test/feed")
local fc = fm and fm.counters or {}
check(fc["use:fluid:thermal:crude_oil"] == 26000 and OIL.amount == 16000,
  "Mekanism tank topped back up and counted (" .. tostring(fc["use:fluid:thermal:crude_oil"]) .. ")")
check(fc["use:fluid:minecraft:lava"] == 7000 and fc["use:fluid:minecraft:steam"] == 3000 and fc["use:fluid:mekanism:brine"] == 6000
  and B1["minecraft:lava"] == 4000 and MEF["minecraft:lava"] == 3000,
  "fluid usage counted from ME and from a tank (lava " .. tostring(fc["use:fluid:minecraft:lava"]) .. ", steam "
  .. tostring(fc["use:fluid:minecraft:steam"]) .. ", brine " .. tostring(fc["use:fluid:mekanism:brine"]) .. ")")
local fsteamAlerts = table.concat(fm and Rf.alertTexts(fm) or {}, " / ")
check(not fsteamAlerts:find("out of an input", 1, true), "a source running low is not 'out' while the input still has some (" .. fsteamAlerts .. ")")
check(fc["use:item:minecraft:coal"] == 26 and fc["use:item:minecraft:iron_ore"] == 11 and inFurn("minecraft:coal") == 16,
  "usage counted from a chest and from ME (" .. tostring(fc["use:item:minecraft:coal"]) .. ", " .. tostring(fc["use:item:minecraft:iron_ore"]) .. ")")
check(fc["use:fluid:minecraft:water"] == 5000 and not fc["fluid:minecraft:water"], "fluid_transfer used = true counts water as usage")
check(Rf.primary(fm) == nil or not Rf.primary(fm):find("^use:"), "usage is never a factory's main output")
local U = SIM.mod(hub, "lib.util")
check(U.shortKey("use:item:minecraft:coal") == "used coal" and U.shortKey("use:fluid:minecraft:water") == "used water (mB)", "usage keys read as 'used ...'")
local tnode = Rf.groupTree(U.now())["test"]
local fh = Rf.hourTotal(fm, "use:item:minecraft:coal")
check(fh > 0 and tnode and tnode.hour["use:item:minecraft:coal"] == fh,
  "group adds up usage (" .. tostring(tnode and tnode.hour["use:item:minecraft:coal"]) .. " vs " .. fh .. ")")
-- chest runs dry and the furnace burns everything
CHEST[1].count, CHEST[2].count = 0, 0
for _, v in pairs(FURN) do if v.name == "minecraft:coal" then v.count = 0 end end
SIM.run(15)
fm = Rf.get("test/feed")
local falerts = table.concat(fm and Rf.alertTexts(fm) or {}, " / ")
check(falerts:find("out of an input item", 1, true) ~= nil, "out of an input item is an alert (" .. falerts .. ")")
-- switched off: nothing is fed
SIM.mod(hub, "hub.commands").exec("modules test/feed off", { src = "terminal" })
SIM.run(15)
for _, v in pairs(FURN) do if v.name == "minecraft:iron_ore" then v.count = 0 end end
B1["minecraft:lava"] = 0
local before, fbefore = exports, fexports
SIM.run(15)
check(exports == before and inFurn("minecraft:iron_ore") == 0 and fexports == fbefore and B1["minecraft:lava"] == 0,
  "nothing is fed while the factory is off")
fm = Rf.get("test/feed")
check(not (fm.flags and table.concat(fm.flags, " "):find("still_running")), "feeder does not trip still_running")
SIM.mod(hub, "hub.commands").exec("modules test/feed on", { src = "terminal" })

print("== nested groups on the pocket and the dashboard")
SIM.run(70) -- a minute tick sends group graphs
local pd = pocket.native.dump()
writeOut("pocket_tree.txt", pd)
check(pd:find("\n%- MOB") ~= nil and pd:find("\n %- DREADFUL") ~= nil, "pocket shows the group tree indented")
local py = 0
for line in (pd .. "\n"):gmatch("(.-)\n") do py = py + 1; if line:find("DREADFUL", 1, true) then break end end
pocket.queue[#pocket.queue + 1] = table.pack("mouse_click", 1, 8, py)
SIM.run(2)
pd = pocket.native.dump()
writeOut("pocket_group.txt", pd)
check(pd:find("MOB/DREADFUL", 1, true) and pd:find("xp (mB)", 1, true) and pd:find("fire", 1, true), "pocket group page shows totals and members")

local function monitor(bx, by)
  local function size(sc)
    return math.floor((bx - 0.3125) * 64 / (6 * sc) + 0.5), math.floor((by - 0.3125) * 64 / (9 * sc) + 0.5)
  end
  local w0, h0 = size(1)
  local t = SIM.makeTerm(w0, h0, true)
  local scale = 1
  t.setTextScale = function(sc) scale = sc; t._T.w, t._T.h = size(sc); t._T.rows = {} end
  t.getTextScale = function() return scale end
  return { types = { "monitor" }, mainThread = false, methods = t, term = t }
end
local dash = SIM.computer(30, nil, { program = "disk/install.lua" })
for k, v in pairs(hub.files) do if k:sub(1, 5) == "disk/" then dash.files[k] = v end end
dash.args, dash.nextProgram = { "view", "dashboard" }, "/startup.lua"
dash.peripherals = { back = modem(), monitor_0 = monitor(8, 6) }
SIM.boot(dash)
SIM.run(80)
local mt = dash.peripherals.monitor_0.term
local dd = mt.dump()
writeOut("dashboard_tree.txt", dd)
local function rowOf(pat)
  local y = 0
  for line in (mt.dump() .. "\n"):gmatch("(.-)\n") do
    y = y + 1
    local x = line:find(pat, 1, true)
    if x then return x, y, line end
  end
end
local _, my, mline = rowOf("[-] MOB")
local dx, dy, dline = rowOf("[-] DREADFUL")
check(my and dy and dy > my and dx > (mline:find("[-] MOB", 1, true)), "dashboard nests DREADFUL under MOB, indented")
check(dline and dline:find("xp (mB)", 1, true) ~= nil, "group header shows the group's own XP rate")
dash.queue[#dash.queue + 1] = table.pack("monitor_touch", "monitor_0", dx + 6, dy)
SIM.run(2)
dd = mt.dump()
writeOut("dashboard_group.txt", dd)
check(dd:find("MOB / DREADFUL", 1, true) and dd:find("MEMBERS", 1, true) and dd:find("TOTALS", 1, true), "tapping a group header opens the group page")
check(dd:find("measured for the whole group", 1, true) ~= nil, "group page marks what is measured for the group")
local fx, fy = rowOf("fire")
dash.queue[#dash.queue + 1] = table.pack("monitor_touch", "monitor_0", fx, fy)
SIM.run(2)
check(mt.dump():find("mob/dreadful/fire", 1, true) ~= nil, "member row opens the farm's page")
local bx2, by2 = rowOf("< BACK")
dash.queue[#dash.queue + 1] = table.pack("monitor_touch", "monitor_0", bx2 + 1, by2)
SIM.run(2)
check(mt.dump():find("MEMBERS", 1, true) ~= nil, "BACK returns to the group page")
dash.queue[#dash.queue + 1] = table.pack("monitor_touch", "monitor_0", bx2 + 1, by2)
SIM.run(2)
local fx2, fy2 = rowOf("[-] DREADFUL")
dash.queue[#dash.queue + 1] = table.pack("monitor_touch", "monitor_0", fx2 + 1, fy2)
SIM.run(2)
check(rowOf("[+] DREADFUL") ~= nil and rowOf("ash") == nil, "[-] folds a group")
check(dash.alive and not dash.crashed, "dashboard running (" .. tostring(dash.crashed) .. ")")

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
