-- Integration test: hub + netbooting agents + views on simulated computers. See README.md (Tests).
dofile(arg[3] .. "/sim.lua")
local OUT = arg[2] .. "/"

local SECRET = "test-secret-0123456789abcdef0123"
local passed, failed = 0, 0
local function check(cond, what)
  if cond then passed = passed + 1; print("  ok   " .. what)
  else failed = failed + 1; print("  FAIL " .. what) end
end
local function writeOut(name, s)
  if not __writefile(OUT .. name, s) then print("could not write " .. name) end
end

---------------------------------------------------------------- mock world
local ME = { items = {} }

local function inventory(types, size)
  local inv = { slots = {}, size = size or 27 }
  function inv.add(name, n)
    for s = 1, inv.size do
      if n <= 0 then break end
      local it = inv.slots[s]
      if not it then local k = math.min(64, n); inv.slots[s] = { name = name, count = k }; n = n - k
      elseif it.name == name and it.count < 64 then local k = math.min(64 - it.count, n); it.count = it.count + k; n = n - k end
    end
    return n
  end
  local m = {
    list = function() local o = {}; for s, it in pairs(inv.slots) do o[s] = { name = it.name, count = it.count } end; return o end,
    size = function() return inv.size end,
    pushItems = function() return 0 end, pullItems = function() return 0 end,
    getItemDetail = function(s) return inv.slots[s] end, getItemLimit = function() return 64 end,
  }
  return { types = types, methods = m, inv = inv }
end

local function meBridge(c)
  local m = {}
  m.isOnline = function() return true end
  m.isConnected = function() return true end
  m.getCraftingCPUs = function() return {} end
  m.getCells = function() return {} end
  m.getItem = function(f) local n = ME.items[f.name]; if n and n > 0 then return { name = f.name, count = n } end end
  m.importItem = function(target, filter)
    local p = c.peripherals[target]
    if not p or not p.inv then error("target " .. tostring(target) .. " not found") end
    local moved = 0
    for s, it in pairs(p.inv.slots) do
      if it.name == filter.name then moved = moved + it.count; p.inv.slots[s] = nil end
    end
    ME.items[filter.name] = (ME.items[filter.name] or 0) + moved
    return moved
  end
  m.getStoredEnergy = function() return 1.5e6 end
  m.getEnergyCapacity = function() return 2e6 end
  m.getEnergyUsage = function() return 340 end
  m.getTotalItemStorage = function() return 1e6 end
  m.getUsedItemStorage = function() local t = 0; for _, v in pairs(ME.items) do t = t + v end; return t end
  return { types = { "me_bridge" }, methods = m }
end

local function detector(limit)
  local d = { limit = limit or 2000, flow = 0 }
  return { types = { "energy_detector" }, d = d, methods = {
    getTransferRate = function() return d.flow end,
    getTransferRateLimit = function() return d.limit end,
    setTransferRateLimit = function(n) d.limit = n end,
    getMaxTransferRate = function() return 1e6 end,
  } }
end

local function cell(e, cap)
  local s = { e = e, cap = cap }
  return { types = { "energy_storage", "powah:energy_cell" }, s = s, methods = {
    getEnergy = function() return s.e end, getEnergyCapacity = function() return s.cap end } }
end

local function mekMachine()
  local s = { mode = "DISABLED" }
  return { types = { "enrichmentChamber" }, s = s, methods = {
    getRedstoneMode = function() return s.mode end, setRedstoneMode = function(m) s.mode = m end,
    getEnergy = function() return 5000 end, getEnergyCapacity = function() return 20000 end,
    getRecipeProgress = function() return 0 end } }
end

local function modem() return { types = { "modem" }, mainThread = false, methods = { isWireless = function() return true end } } end

-- A monitor wall of bx x by blocks, sized like CC: chars = round((blocks - 5/16) * 64 / (6|9 * scale)).
local function monitor(bx, by)
  local function size(s)
    return math.floor((bx - 0.3125) * 64 / (6 * s) + 0.5), math.floor((by - 0.3125) * 64 / (9 * s) + 0.5)
  end
  local w0, h0 = size(1)
  local t = SIM.makeTerm(w0, h0, true)
  local scale = 1
  t.setTextScale = function(s) scale = s; t._T.w, t._T.h = size(s); t._T.rows = {} end
  t.getTextScale = function() return scale end
  return { types = { "monitor" }, mainThread = false, methods = t, term = t }
end

local CHAT = {}
local function chatBox()
  return { types = { "chatBox" }, methods = {
    sendToast = function(msg, title, user) CHAT[#CHAT + 1] = { "toast", user, title, msg }; return true end,
    sendMessageToPlayer = function(msg, user) CHAT[#CHAT + 1] = { "msg", user, msg }; return true end,
    sendMessage = function(msg) CHAT[#CHAT + 1] = { "all", msg }; return true end,
  } }
end

local function drive()
  return { types = { "drive" }, methods = {
    hasData = function() return true end, getMountPath = function() return "disk" end,
    setDiskLabel = function() end, isDiskPresent = function() return true end } }
end

---------------------------------------------------------------- computers
local function installNetboot(c, role)
  SIM.writeFile(c, "/startup.lua", __readfile(SRC .. "/boot/startup.lua"))
  SIM.writeFile(c, "/fm/boot/sha256.lua", __readfile(SRC .. "/lib/sha256.lua"))
  SIM.writeFile(c, "/fm/boot/net.lua", __readfile(SRC .. "/lib/net.lua"))
  SIM.writeFile(c, "/fm/config", textutils.serialize({ secret = SECRET, role = role }))
end

local hub = SIM.computer(1, "hub", { program = "/fm/code/hub/main.lua" })
hub.recordTerm = true
SIM.copyTree(hub, SRC, "/fm/code")
-- profiles the test world needs that are not shipped in src/
local FIXTURES = { ["profiles/metals/iron_smelter.lua"] = __readfile(arg[3] .. "/fixtures/profiles/metals/iron_smelter.lua") }
for rel, body in pairs(FIXTURES) do SIM.writeFile(hub, "/fm/code/" .. rel, body) end
SIM.writeFile(hub, "/fm/config", textutils.serialize({ secret = SECRET, role = "hub" }))
SIM.writeFile(hub, "/fm/hub_settings.lua", [[
return { embed = { dashboard = true, chatbox = true, signs = true, hud = true }, shed = { step = 30 }, github = { repo = "test/repo", branch = "main", path = "src/" } }
]])
SIM.writeFile(hub, "/fm/view_settings.lua", [[
return { chatbox = { players = { "Tester" } } }
]])
local SIGN = { lines = {}, updates = 0 }
local GLASSES = { texts = {}, updates = 0 }
hub.peripherals = { top = modem(), me_bridge_0 = meBridge(hub), monitor_0 = monitor(8, 6),
  drive_0 = drive(), chatBox_0 = chatBox(),
  display_link_0 = { types = { "Create_DisplayLink" }, methods = {
    getSize = function() return 3, 16 end, clear = function() SIGN.lines = {} end,
    setCursorPos = function(x, y) SIGN.y = y end, write = function(s) SIGN.lines[SIGN.y] = s end,
    update = function() SIGN.updates = SIGN.updates + 1 end } },
  smartGlasses_0 = { types = { "smartGlasses" }, methods = {
    createText = function(p) if type(p) ~= "table" then error("expected table") end; GLASSES.texts[#GLASSES.texts + 1] = p.text; return {} end,
    clear = function() GLASSES.texts = {} end, update = function() GLASSES.updates = GLASSES.updates + 1 end } } }

local iron = SIM.computer(5, "metals/iron_smelter")
installNetboot(iron, "agent")
iron.peripherals = { back = modem(), me_bridge_1 = nil, ["minecraft:barrel_0"] = inventory({ "minecraft:barrel", "inventory" }),
  energy_detector_0 = detector(2000), monitor_1 = monitor(4, 4) }
iron.peripherals.me_bridge_1 = meBridge(iron)

local gold = SIM.computer(6, "metals/gold_line")
installNetboot(gold, "agent")
gold.peripherals = { top = modem(), ["minecraft:barrel_1"] = inventory({ "minecraft:barrel", "inventory" }),
  ["minecraft:chest_0"] = inventory({ "minecraft:chest", "inventory" }), energy_detector_1 = detector(5000) }
gold.peripherals.me_bridge_2 = meBridge(gold)
gold.peripherals["minecraft:chest_0"].inv.add("minecraft:cobblestone", 100)

local power = SIM.computer(7, "power/cells")
installNetboot(power, "agent")
power.peripherals = { top = modem(), powah_cell_0 = cell(8e6, 10e6) }

local mek = SIM.computer(8, "chem/enricher")
installNetboot(mek, "agent")
mek.peripherals = { top = modem(), enrichmentChamber_0 = mekMachine() }

local pocket = SIM.computer(20, nil)
installNetboot(pocket, "view:pocket")
pocket.termW, pocket.termH, pocket.recordTerm = 26, 20, true
pocket.peripherals = { back = modem() }

local driver = SIM.computer(30, nil, { program = "/driver.lua" })
SIM.copyTree(driver, SRC .. "/lib", "/fm/code/lib")
SIM.writeFile(driver, "/fm/config", textutils.serialize({ secret = SECRET, role = "view:test" }))
SIM.writeFile(driver, "/driver.lua", [[
package.path = "/fm/code/?.lua;" .. package.path
local c = require("lib.client").connect("test")
parallel.waitForAny(c.loop, function()
  while true do
    local _, line = os.pullEvent("test_cmd")
    RESULTS[#RESULTS + 1] = { line = line, res = c.command(line, "tester") }
  end
end)
]])
driver.peripherals = { top = modem() }
local RESULTS = {}

---------------------------------------------------------------- physics (per simulated second)
local drain = 0
SIM.physics = function(sec)
  local d0 = iron.peripherals.energy_detector_0.d
  if d0.limit > 0 then iron.peripherals["minecraft:barrel_0"].inv.add("minecraft:iron_ingot", 2); d0.flow = 100 else d0.flow = 0 end
  local d1 = gold.peripherals.energy_detector_1.d
  local signalled = false
  for _, v in pairs(gold.rs) do if v > 0 then signalled = true end end
  if not signalled then gold.peripherals["minecraft:barrel_1"].inv.add("minecraft:gold_ingot", 1); d1.flow = 50 else d1.flow = 0 end
  local s = power.peripherals.powah_cell_0.s
  s.e = math.max(0, math.min(s.cap, s.e + (300 - d0.flow - d1.flow) * 20 - drain))
end

local function cmd(line)
  driver.queue[#driver.queue + 1] = table.pack("test_cmd", line)
  SIM.run(2)
  local r = RESULTS[#RESULTS]
  return r and r.line == line and r.res or { "(no result)" }
end
local function chat(user, msg)
  local cb = hub
  cb.queue[#cb.queue + 1] = table.pack("chat", user, msg, "uuid", false)
end
local function H() return SIM.mod(hub, "hub.registry") and hub.env and hub end
local function hubModules()
  -- reach into the hub's registry via the loaded module's state table
  local R = SIM.mod(hub, "hub.registry")
  return R and R.__H and R.__H.modules
end

---------------------------------------------------------------- run
print("== boot")
SIM.boot(hub)
SIM.run(1)
for _, c in ipairs({ iron, gold, power, mek, pocket }) do SIM.boot(c) end
SIM.boot(driver)
driver.env.RESULTS = RESULTS
SIM.run(60)

for _, c in pairs(SIM.computers) do
  check(c.alive and not c.crashed, ("#%d alive (%s)"):format(c.id, tostring(c.crashed)))
end
check(iron.files["fm/code/.version"] ~= nil, "iron agent netbooted code")
check(pocket.files["fm/code/views/pocket.lua"] ~= nil, "pocket netbooted view code")
check(pocket.files["fm/code/hub/main.lua"] == nil, "view role does not get hub code")

local status = cmd("modules")
print("  " .. table.concat(status, "\n  "))
check(#status == 4, "hub lists 4 modules")

print("== production, 3 minutes")
SIM.run(180)
local st = cmd("modules metals status")
print("  " .. table.concat(st, "\n  "))
check(ME.items["minecraft:iron_ingot"] and ME.items["minecraft:iron_ingot"] > 300, "iron reached ME: " .. tostring(ME.items["minecraft:iron_ingot"]))
check(table.concat(st, "\n"):find("iron_ingot"), "hub reports iron rate")

print("== switching via chat")
chat("Tester", "$fm modules metals off")
SIM.run(5)
check(iron.peripherals.energy_detector_0.d.limit == 0, "iron power gate closed")
check((gold.rs.top or 0) == 0 and (gold.rs.left or 0) == 15, "gold redstone signal on free sides (left=" .. tostring(gold.rs.left) .. ", top=" .. tostring(gold.rs.top) .. ")")
local replies = {}
for _, e in ipairs(CHAT) do replies[#replies + 1] = table.concat(e, " | ") end
print("  chat: " .. table.concat(replies, "\n  chat: "))
check(#CHAT > 0, "chat box replied")
chat("Mallory", "$fm modules master off")
SIM.run(5)
check(iron.peripherals.energy_detector_0.d.limit == 0 and power.rs.left ~= 15, "unlisted player cannot switch")
chat("Tester", "$fm modules metals on")
SIM.run(5)
check(iron.peripherals.energy_detector_0.d.limit == 2000, "iron power gate restored to 2000")
check((gold.rs.left or 0) == 0, "gold redstone released")

print("== stock rule")
ME.items["minecraft:iron_ingot"] = 50
print("  " .. table.concat(cmd("rules add minecraft:iron_ingot 100 400"), "\n  "))
SIM.run(240)
print("  " .. table.concat(cmd("rules"), "\n  "))
check(iron.peripherals.energy_detector_0.d.limit == 0, "iron held by rule once stock >= 400 (ME " .. tostring(ME.items["minecraft:iron_ingot"]) .. ")")
ME.items["minecraft:iron_ingot"] = 10
SIM.run(45)
check(iron.peripherals.energy_detector_0.d.limit == 2000, "iron resumes below 100")
cmd("rules del minecraft:iron_ingot")

print("== load shedding")
drain = 400000
SIM.run(150)
print("  " .. table.concat(cmd("power"), "\n  "))
check(iron.peripherals.energy_detector_0.d.limit == 0, "priority 30 shed first")
SIM.run(60)
check(mek.peripherals.enrichmentChamber_0.s.mode == "HIGH", "priority 50 shed next (mek mode " .. mek.peripherals.enrichmentChamber_0.s.mode .. ")")
drain = -1000000
SIM.run(240)
print("  " .. table.concat(cmd("power"), "\n  "))
check(iron.peripherals.energy_detector_0.d.limit == 2000 and mek.peripherals.enrichmentChamber_0.s.mode == "DISABLED", "everything restored after recovery")
drain = 0
local pw = table.concat(cmd("power"), " | ")
check(pw:find("ME energy 3.0M / 4.0M FE", 1, true) and pw:find("ME use 680 FE/t", 1, true),
  "ME power shown in FE, 2 FE per AE (" .. pw .. ")")

print("== security")
local captured
SIM.tap = function(from, to, msg, proto) if to == 6 and type(msg) == "table" and msg.d and msg.d:find('t="SET"') then captured = msg end end
cmd("modules gold_line off")
SIM.run(3)
cmd("modules gold_line on")
SIM.run(3)
SIM.tap = nil
check(captured ~= nil, "captured a SET to gold_line")
local gnet = SIM.mod(gold, "lib.net")
local rej0 = gnet.stats.rejected
SIM.rednetSend(1, 6, captured, "fmnet")              -- replay of the OFF command
SIM.rednetSend(66, 6, { fm = 1, d = 'return {}', m = "00" }, "fmnet") -- forged
local forged = SIM.deepcopy(captured)
forged.d = forged.d:gsub("desired=false", "desired=true")
SIM.rednetSend(1, 6, forged, "fmnet")                -- tampered
SIM.run(3)
check(gnet.stats.rejected >= rej0 + 3, ("replayed/forged/tampered rejected (%d)"):format(gnet.stats.rejected - rej0))
check((gold.rs.left or 0) == 0, "gold still on after attacks")

print("== offline detection and hub reboot")
mek.alive = false
SIM.run(90)
local alerts = cmd("alerts")
print("  " .. table.concat(alerts, "\n  "))
check(table.concat(alerts, "\n"):find("chem/enricher: offline"), "enricher offline alert")
local toasts = 0
for _, e in ipairs(CHAT) do if e[1] == "toast" and e[4]:find("offline") then toasts = toasts + 1 end end
check(toasts == 1, "exactly one offline toast (" .. toasts .. ")")
SIM.boot(hub)
SIM.run(30)
st = cmd("modules")
print("  " .. table.concat(st, "\n  "))
check(#st == 4, "registry restored after hub reboot")
check(table.concat(st, "\n"):find("iron_smelter%s+running"), "iron running after hub reboot")

print("  sign: " .. table.concat(SIGN.lines, " / "))
print("  hud:  " .. table.concat(GLASSES.texts, " / "))
check(SIGN.lines[1] and SIGN.lines[1]:find("^Power") and SIGN.lines[2]:find("^Online"), "display link shows power and online")
check(SIGN.lines[3] == "Alerts 1", "display link shows alert count")
check(#GLASSES.texts == 1 and GLASSES.texts[1]:find("enricher"), "HUD shows exactly the offline module")

print("== agent reboot keeps counters")
local before = SIM.mod(iron, "lib.store") and textutils.unserialize(iron.files["fm/state/counters"]).c["item:minecraft:iron_ingot"]
SIM.boot(iron)
SIM.run(20)
local after = textutils.unserialize(iron.files["fm/state/counters"]).c["item:minecraft:iron_ingot"]
check(before and after and after >= before, ("iron counter survives reboot (%s -> %s)"):format(tostring(before), tostring(after)))

print("== floppy installer")
chat("Tester", "$fm floppy")
SIM.run(5)
check(hub.files["disk/install.lua"] and hub.files["disk/fm/secret"] == SECRET, "floppy written")
local fresh = SIM.computer(9, "misc/new_one", { program = "disk/install.lua" })
for k, v in pairs(hub.files) do if k:sub(1, 5) == "disk/" then fresh.files[k] = v end end
fresh.args = { "agent" }
fresh.nextProgram = "/startup.lua"
fresh.peripherals = { top = modem() }
SIM.boot(fresh)
SIM.run(30)
check(fresh.alive and fresh.files["fm/code/.version"], "floppy-installed agent netbooted")
st = cmd("modules misc")
print("  " .. table.concat(st, "\n  "))
check(table.concat(st, "\n"):find("misc/new_one"), "new module registered itself")

print("== update from (mocked) GitHub")
local OVERRIDE = {
  ["profiles/default.lua"] = __readfile(SRC .. "/profiles/default.lua") .. "\n-- v2 marker\n",
}
local function walk(dir, rel, out)
  for _, n in ipairs(__list(dir)) do
    local full, r = dir .. "/" .. n, rel == "" and n or (rel .. "/" .. n)
    if __isdir(full) then walk(full, r, out) else out[#out + 1] = r end
  end
  return out
end
local function respond(body) return { readAll = function() return body end, close = function() end } end
SIM.http = { get = function(req)
  local url = type(req) == "table" and req.url or req
  if url:find("/commits/main$") then return respond('{"sha":"c0ffee00112233"}') end
  if url:find("/git/trees/") then
    local parts = {}
    for _, r in ipairs(walk(SRC, "", {})) do parts[#parts + 1] = ('{"path":"src/%s","type":"blob"}'):format(r) end
    for rel in pairs(FIXTURES) do parts[#parts + 1] = ('{"path":"src/%s","type":"blob"}'):format(rel) end
    parts[#parts + 1] = '{"path":"README.md","type":"blob"}'
    return respond('{"sha":"t1","truncated":false,"tree":[' .. table.concat(parts, ",") .. ']}')
  end
  local rel = url:match("/c0ffee00112233/src/(.+)$")
  if rel then return respond(OVERRIDE[rel] or FIXTURES[rel] or __readfile(SRC .. "/" .. rel)) end
  return nil, "404 " .. url
end }
for _, c in pairs(SIM.computers) do if c.env then c.env.http = SIM.http end end
local ironBoots = iron.boots
chat("Tester", "$fm update")
SIM.run(60)
for _, e in ipairs(CHAT) do if e[1] == "msg" then print("  chat: " .. e[3]) end end
check(hub.files["fm/code/.commit"] == "c0ffee00112233", "hub swapped in the new tree")
check(iron.boots > ironBoots, "agents rebooted after update")
check((iron.files["fm/code/profiles/default.lua"] or ""):find("v2 marker"), "agent fetched the changed profile")
check(hub.files["fm/code.old/hub/main.lua"] ~= nil, "previous code kept for rollback")
st = cmd("modules")
print("  " .. table.concat(st, "\n  "))
check(#st == 5 and not table.concat(st, "\n"):find("metals/%S+%s+offline"), "all modules back after update")

print("== no false still_running after switch-off")
local stillRunning = 0
SIM.tap = function(from, to, msg) if from == 5 and type(msg) == "table" and msg.d and msg.d:find("still_running") then stillRunning = stillRunning + 1 end end
cmd("modules iron_smelter off")
SIM.run(60)
SIM.tap = nil
check(stillRunning == 0, "no still_running while the buffer drains (" .. stillRunning .. " reports)")
cmd("modules iron_smelter on")
SIM.run(10)

print("== dashboard touch")
local mon = hub.peripherals.monitor_0.term
local function findRow(pat)
  local y = 0
  for line in (mon.dump() .. "\n"):gmatch("(.-)\n") do
    y = y + 1
    local x = line:find(pat)
    if x then return x, y end
  end
end
local function touch(x, y) hub.queue[#hub.queue + 1] = table.pack("monitor_touch", "monitor_0", x, y) end
local gx, gy = findRow(" METALS ")
check(gy ~= nil, "METALS group header drawn")
if not gy then print(mon.dump()); print(hub.files["fm/log.txt"]) end
local function chip(y)
  local n = 0
  for line in (mon.dump() .. "\n"):gmatch("(.-)\n") do
    n = n + 1
    if n == y then return (line:find("O[NF]F? +$")) end
  end
end
touch(chip(gy) + 1, gy)
SIM.run(5)
check(iron.peripherals.energy_detector_0.d.limit == 0, "the group's ON chip switched metals off")
gx, gy = findRow(" METALS ")
writeOut("dashboard_group_off.txt", mon.dump())
touch(chip(gy) + 1, gy)
SIM.run(5)
check(iron.peripherals.energy_detector_0.d.limit == 2000, "tapping the chip again switched metals on")
touch(gx + 2, gy)
SIM.run(2)
writeOut("dashboard_group_page.txt", mon.dump())
check(mon.dump():find("MEMBERS", 1, true) and mon.dump():find("iron_smelter", 1, true), "tapping the group name opens the group page")
touch(3, 1)
SIM.run(2)
local tx, ty = findRow("iron_smelter")
touch(tx, ty + 1)
SIM.run(2)
writeOut("dashboard_detail.txt", mon.dump())
check(mon.dump():find("< BACK") and mon.dump():find("metals/iron_smelter"), "tile opens the detail page")
local ox, oy = findRow(" TURN OFF ")
touch(ox + 2, oy)
SIM.run(5)
check(iron.peripherals.energy_detector_0.d.limit == 0, "detail OFF button works")
ox, oy = findRow(" TURN ON ")
touch(ox + 2, oy)
SIM.run(5)
check(iron.peripherals.energy_detector_0.d.limit == 2000, "detail ON button works")
touch(3, 1)
SIM.run(2)
check(hub.peripherals.monitor_0.term.getTextScale() == 1 and mon.getSize() == 82, "8x6 wall picks text scale 1 (82 columns)")
local ex, ey = findRow(" EVENTS ")
check(ey ~= nil, "tabs drawn on a narrow wall")
touch(ex + 1, ey)
SIM.run(2)
writeOut("dashboard_events.txt", mon.dump())
check(mon.dump():find("%d%d:%d%d module metals/iron_smelter ON by dashboard") ~= nil, "EVENTS tab lists events")
touch(8, ey) -- the FACTORIES tab, left of EVENTS on the same row
SIM.run(2)
check(findRow(" METALS ") ~= nil, "FACTORIES tab shows the tiles again")

print("== hub terminal: wrapping and scrolling")
local hu = SIM.mod(hub, "lib.util")
local long = "this is a deliberately long log message that would never fit on the 51 column hub terminal END1"
hu.log("I", long)
for _, l in ipairs(SIM.mod(hub, "hub.commands").exec("modules", { src = "terminal" })) do hu.log(" ", l) end
local function screen() return hub.native.dump() end
local flat = screen():gsub("%s+", " ")
check(flat:find("would never fit on the 51 column hub terminal END1", 1, true) ~= nil, "long log line wraps instead of being cut")
check(flat:find("metals/iron_smelter running", 1, true) ~= nil, "modules list fits the hub terminal")
writeOut("hub_terminal.txt", screen())
for _ = 1, 3 do hub.queue[#hub.queue + 1] = table.pack("key", keys.pageUp, false) end
SIM.run(1)
writeOut("hub_terminal_scrolled.txt", screen())
check(hu.logOffset > 0 and screen():find("[log -", 1, true) ~= nil, "PgUp scrolls the log back and the header says so")
for _ = 1, 3 do hub.queue[#hub.queue + 1] = table.pack("key", keys.pageDown, false) end
SIM.run(1)
check(hu.logOffset == 0, "PgDn returns to the newest lines")

---------------------------------------------------------------- dumps
SIM.run(65)
writeOut("dashboard.txt", hub.peripherals.monitor_0.term.dump())
writeOut("factory_screen.txt", iron.peripherals.monitor_1.term.dump())
writeOut("pocket.txt", pocket.native.dump())
local logs = {}
for _, c in pairs(SIM.computers) do
  local u = c.env and c.env.package.loaded["lib.util"]
  logs[#logs + 1] = ("===== #%d %s\n%s\n%s"):format(c.id, tostring(c.label), table.concat(c.out, "\n"),
    u and type(u) == "table" and table.concat((function()
      local t = {}
      for i, e in ipairs(u.logLines) do t[i] = type(e) == "table" and e.text or tostring(e) end
      return t
    end)(), "\n") or "")
end
writeOut("logs.txt", table.concat(logs, "\n"))
print(("traffic: %d messages"):format(SIM.traffic))
print(("RESULT: %d passed, %d failed"):format(passed, failed))
