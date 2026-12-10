-- Netboot loader (installed as /startup.lua on agents and views).
-- 1. Ask the hub for the signed manifest of this role's code.
-- 2. Download files whose hash changed (content-addressed, verified against the manifest).
-- 3. Run the role's entry point from /fm/code. If the hub is unreachable, run the cached copy.
-- Uses frozen copies of sha256/net in /fm/boot so a bad update can't break booting.
package.path = "/fm/boot/?.lua;" .. package.path
local net = require("net")
local sha = require("sha256")

local CODE, STAGE = "/fm/code", "/fm/stage"

local function readFile(p)
  local h = fs.open(p, "rb"); if not h then return nil end
  local s = h.readAll(); h.close(); return s
end
local function writeFile(p, s)
  local d = fs.getDir(p)
  if d ~= "" and not fs.exists(d) then fs.makeDir(d) end
  local h = assert(fs.open(p, "wb")); h.write(s); h.close()
end
local function loadTable(p)
  local s = readFile(p)
  if not s then return nil end
  local ok, v = pcall(textutils.unserialize, s)
  return ok and v or nil
end

term.clear(); term.setCursorPos(1, 1)
local cfg = loadTable("/fm/config")
if not cfg or not cfg.secret then print("No /fm/config. Run the installer first."); return end
local role = cfg.role or "agent"
print("netboot: role " .. role .. ", computer #" .. os.getComputerID())

local ok, err = sha.selftest()
if not ok then print("sha256 self-test failed: " .. err); return end

net.init(cfg.secret)
local modem = net.openModem(cfg.modem)

local function sync()
  if not modem then return false, "no ender modem" end
  local have = readFile(CODE .. "/.version")
  local rid = tostring(math.random(1, 2 ^ 30))
  local msg, rerr = net.request(cfg.hub, "CODE_REQ", { role = role, label = os.getComputerLabel(), have = have, rid = rid },
    "CODE_MANIFEST", 6)
  if not msg and cfg.hub then
    -- hub may have moved to a new computer: try a broadcast once
    msg, rerr = net.request(nil, "CODE_REQ", { role = role, label = os.getComputerLabel(), have = have, rid = rid },
      "CODE_MANIFEST", 6)
  end
  if not msg then return false, rerr end
  if msg.b.role ~= "hub" then return false, "manifest not from a hub" end
  if cfg.hub ~= msg.f then
    cfg.hub = msg.f
    writeFile("/fm/config", textutils.serialize(cfg))
  end
  local man = msg.b
  if man.version == have then return true, "up to date (" .. have .. ")" end

  print("updating to " .. man.version)
  local old = loadTable(CODE .. "/.hashes") or {}
  if fs.exists(STAGE) then fs.delete(STAGE) end
  for path, hash in pairs(man.files) do
    local data
    if old[path] == hash and fs.exists(fs.combine(CODE, path)) then
      data = readFile(fs.combine(CODE, path))
    else
      write("  " .. path .. " ")
      local derr
      data, derr = net.fetchFile(msg.f, path, hash)
      print(data and "ok" or "FAILED")
      if not data then return false, derr end
    end
    writeFile(fs.combine(STAGE, path), data)
  end
  writeFile(STAGE .. "/.version", man.version)
  writeFile(STAGE .. "/.hashes", textutils.serialize(man.files))
  if fs.exists(CODE) then fs.delete(CODE) end
  fs.move(STAGE, CODE)

  -- self-update the loader and its frozen libs (already verified by hash)
  for src, dst in pairs({ ["boot/startup.lua"] = "/startup.lua", ["lib/sha256.lua"] = "/fm/boot/sha256.lua",
    ["lib/net.lua"] = "/fm/boot/net.lua" }) do
    local data = readFile(fs.combine(CODE, src))
    if data and data ~= readFile(dst) then writeFile(dst, data) end
  end
  return true, "updated to " .. man.version
end

local sOk, sMsg = sync()
print(sOk and sMsg or ("hub unreachable (" .. tostring(sMsg) .. "), using cached code"))

local entry
if role == "agent" then entry = CODE .. "/agent/main.lua"
else
  local view = role:match("^view:(%w+)$")
  entry = view and (CODE .. "/views/" .. view .. ".lua")
end
if not entry or not fs.exists(entry) then
  print("no code to run for role " .. role .. "; retrying in 30 s")
  sleep(30)
  os.reboot()
end

local started = os.clock()
shell.run(entry)
-- the program stopped (crash or Ctrl+T). Reboot after a delay so a crash loop stays slow.
print("program exited; rebooting in " .. ((os.clock() - started < 60) and 30 or 5) .. " s (Ctrl+T to stay in the shell)")
sleep((os.clock() - started < 60) and 30 or 5)
os.reboot()
