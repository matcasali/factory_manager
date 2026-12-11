-- Try a driver by hand on a factory computer, without the hub.
--   /fm/code/agent/try <driver> [key=value ...] [on|off]
-- Values: numbers and true/false are converted; a,b,c becomes a list.
-- Sensors: init, then read() 3 times 2 s apart, printing counters, gauges and flags.
-- Actuators: apply on/off if given, then read() and print the state it reports.
-- Stop the agent first (Ctrl+T twice): both would use the same peripherals.
-- Note: me_import really moves items into ME while you try it.
package.path = "/fm/code/?.lua;/fm/code/?/init.lua;" .. package.path
local util = require("lib.util")
local P = require("agent.profile")

local args = { ... }
local name = table.remove(args, 1)
if not name then
  print("usage: /fm/code/agent/try <driver> [key=value ...] [on|off]")
  print("e.g.   /fm/code/agent/try tank_level tank=mekanism:basic_fluid_tank_0 capacity=32000")
  return
end

local cfg, action = { driver = name }, nil
for _, a in ipairs(args) do
  local k, v = a:match("^([%w_]+)=(.*)$")
  if k then
    if v == "true" then v = true
    elseif v == "false" then v = false
    elseif tonumber(v) then v = tonumber(v)
    elseif v:find(",") then
      local t = {}
      for part in v:gmatch("[^,]+") do t[#t + 1] = part end
      v = t
    end
    cfg[k] = v
  elseif a == "on" or a == "off" then
    action = a
  else
    print("bad argument: " .. a); return
  end
end

local d, err = P.driver(name)
if not d then print("cannot load drivers/" .. name .. ": " .. tostring(err)); return end

local label = os.getComputerLabel()
local okP, profile = pcall(P.load, label and P.resolveName(label) or "default")
if not okP then print("profile: " .. tostring(profile)); profile = {} end

local counters = {}
local ctx = {
  label = label or "?", profile = profile, util = util, now = util.now,
  log = print, warn = print, debug = print,
  add = function(key, delta) if delta and delta ~= 0 then counters[key] = (counters[key] or 0) + delta end end,
  gauge = function(rep, key, v) rep.gauges[key] = (rep.gauges[key] or 0) + v end,
  gaugeMax = function(rep, key, v) rep.gauges[key] = math.max(rep.gauges[key] or v, v) end,
  flag = function(rep, f) rep.flags[f] = true end,
  active = function(rep) rep.active = true end,
}

local okI, st, ierr = pcall(d.init, cfg, ctx)
if not okI then print("init crashed: " .. tostring(st)); return end
if not st then print("init failed: " .. tostring(ierr)); return end
print(("%s (%s) initialised"):format(name, d.kind or "?"))

local function show(rep)
  for _, k in ipairs(util.sortedKeys(counters)) do print(("  counter %s = %s"):format(k, util.fmt(counters[k], 2))) end
  for _, k in ipairs(util.sortedKeys(rep.gauges)) do print(("  gauge   %s = %s"):format(k, util.fmt(rep.gauges[k], 3))) end
  for _, f in ipairs(util.sortedKeys(rep.flags)) do print("  flag    " .. f) end
  if rep.active then print("  active") end
end

if d.kind == "actuator" then
  if action then
    local okA, res, aerr = pcall(d.apply, st, action == "on", ctx)
    print("apply " .. action .. ": " .. ((okA and res) and "ok" or tostring(okA and aerr or res)))
  end
  local rep = { gauges = {}, flags = {}, active = false }
  local okR, v = pcall(d.read, st, rep, ctx)
  print("reads back: " .. (okR and tostring(v) or ("error " .. tostring(v))) .. "  (true = on, false = off, nil = unknown)")
  show(rep)
else
  for i = 1, 3 do
    local rep = { gauges = {}, flags = {}, active = false }
    local okR, rerr = pcall(d.read, st, rep, ctx)
    print(("read %d:%s"):format(i, okR and "" or (" error " .. tostring(rerr))))
    show(rep)
    if i < 3 then
      if d.sample then
        for _ = 1, 40 do pcall(d.sample, st); sleep(0.05) end -- 2 s, every tick
      else
        sleep(2)
      end
    end
  end
end
