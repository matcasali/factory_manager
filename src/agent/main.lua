-- Factory agent runtime. Identical on every factory computer; behaviour comes from
-- the profile picked by the computer label (see agent/profile.lua).
package.path = "/fm/code/?.lua;/fm/code/?/init.lua;" .. package.path

local util = require("lib.util")
local store = require("lib.store")
local net = require("lib.net")
local P = require("agent.profile")
local screen = require("agent.screen")

local CONFIG, COUNTERS, DESIRED = "/fm/config", "/fm/state/counters", "/fm/state/desired"

local cfg = store.load(CONFIG)
if not cfg or not cfg.secret then error("no /fm/config with a secret - run the installer", 0) end

local label = os.getComputerLabel()
if not label or label == "" then
  print("This computer has no label. Name it after the factory, e.g.")
  print("  label set metals/ore_processing")
  print("then reboot.")
  return
end

net.init(cfg.secret)
local modemName, merr = net.openModem(cfg.modem)
if not modemName then util.warn(merr .. " - running offline") end

local codeVersion = store.readFile("/fm/code/.version") or "dev"
local profileName = P.resolveName(label)
local profile = P.load(profileName)

---------------------------------------------------------------- state

local counters = store.load(COUNTERS)
if type(counters) ~= "table" or type(counters.c) ~= "table" then
  -- gen identifies this counter series; the hub rebases when it changes (disk wiped)
  counters = { gen = ("%x%x"):format(os.getComputerID(), os.epoch("utc")), c = {} }
end
counters.g = type(counters.g) == "table" and counters.g or {} -- group path -> counters (sensors with group = ...)
local countersDirty = true

local saved = store.load(DESIRED)
local desired = (saved and saved.on ~= nil) and saved.on or (profile.default_on ~= false)
local hubId = cfg.hub
local welcomed = false
local interval = profile.report_interval or 5
local lastHub = nil          -- epoch ms of the last message from the hub
local lastActive = 0
local actual = nil
local switchFault = nil
local startedAt = os.epoch("utc")
local lastSwitchAt = startedAt
local debugOn = cfg.debug

local sensors, actuators, problems = {}, {}, {}
local lastReport = nil       -- last report body, for the screen

---------------------------------------------------------------- driver context

local ctx = {
  label = label,
  profile = profile,
  util = util,
  now = util.now,
  log = util.info,
  warn = util.warn,
  debug = function(...) if debugOn then util.log("D", ...) end end,
  add = function(key, delta)
    if delta and delta ~= 0 then
      counters.c[key] = (counters.c[key] or 0) + delta
      countersDirty = true
    end
  end,
  gauge = function(rep, key, v) rep.gauges[key] = (rep.gauges[key] or 0) + v end,
  gaugeMax = function(rep, key, v) rep.gauges[key] = math.max(rep.gauges[key] or v, v) end,
  flag = function(rep, name) rep.flags[name] = true end,
  active = function(rep) rep.active = true end,
  isOn = function() return desired end, -- the factory is meant to be on
}

local function rebuild()
  util.forgetMethods()
  sensors, actuators, problems = P.build(profile, ctx)
  util.info(("profile %s: %d sensors, %d switches"):format(profileName, #sensors, #actuators))
end

---------------------------------------------------------------- switching

local lastApply = 0

-- All actuators agree -> that state; any disagreement or unreadable -> nil.
local function combine(states, n)
  if n == 0 then return nil end
  local first = states[1]
  for i = 2, n do if states[i] ~= first then return nil end end
  return first
end

-- Apply desired to every actuator and read back. Returns ok, actualState, err.
local function applySwitch()
  if #actuators == 0 then actual = nil; return true, nil end
  local err
  for _, a in ipairs(actuators) do
    local ok, res, e = pcall(a.driver.apply, a.st, desired, ctx)
    if not ok or not res then err = err or (a.id .. ": " .. tostring(ok and e or res)) end
  end
  local states = {}
  for i, a in ipairs(actuators) do
    local ok, v = pcall(a.driver.read, a.st, { flags = {}, gauges = {} }, ctx)
    if ok then states[i] = v end
  end
  actual = combine(states, #actuators)
  lastApply = util.now()
  if err then switchFault = err
  elseif actual ~= desired then switchFault = "actuator reads " .. tostring(actual) .. ", wanted " .. tostring(desired)
  else switchFault = nil end
  return switchFault == nil, actual, switchFault
end

local function setDesired(on, why)
  if on ~= desired then lastSwitchAt = util.now() end
  desired = on
  store.save(DESIRED, { on = on })
  local ok, act, err = applySwitch()
  util.info(("switch %s (%s) -> %s"):format(on and "ON" or "OFF", why or "?", ok and "ok" or ("FAULT " .. tostring(err))))
  if hubId then
    net.send(hubId, ok and "ACK" or "FAULT", { label = label, desired = desired, actual = act, err = err })
  end
end

---------------------------------------------------------------- reporting

local function helloBody()
  local sn, an = {}, {}
  for _, s in ipairs(sensors) do sn[#sn + 1] = s.id end
  for _, a in ipairs(actuators) do an[#an + 1] = a.id end
  return {
    label = label, role = "agent", profile = profileName, code = codeVersion,
    sensors = sn, switches = an, desired = desired,
    priority = profile.priority, produces = profile.produces, primary = profile.primary,
    interval = interval,
  }
end

-- A sensor with `group = "mob/dreadful"` counts for that group instead of this factory:
-- its counters and gauges go to rep.groups[path]; its flags stay here (this computer
-- is where it gets fixed) and it never marks this factory active.
local function groupPath(cfg)
  local g = type(cfg.group) == "string" and cfg.group:gsub("^/+", ""):gsub("/+$", "") or ""
  return g ~= "" and g or nil
end

local function groupScope(path, rep)
  rep.groups = rep.groups or {}
  local gr = rep.groups[path]
  if not gr then
    counters.g[path] = counters.g[path] or {}
    gr = { counters = counters.g[path], gauges = {} }
    rep.groups[path] = gr
  end
  local grep = setmetatable({ counters = gr.counters, gauges = gr.gauges, flags = rep.flags }, {
    __index = rep,
    __newindex = function(_, k, v) if k ~= "active" then rep[k] = v end end,
  })
  local gctx = setmetatable({
    add = function(key, delta)
      if delta and delta ~= 0 then
        gr.counters[key] = (gr.counters[key] or 0) + delta
        countersDirty = true
      end
    end,
    active = function() end,
  }, { __index = ctx })
  return grep, gctx
end

local function collect()
  local rep = { counters = counters.c, gauges = {}, flags = {}, active = false }
  for _, p in ipairs(problems) do rep.flags[p] = true end

  local tasks = {}
  for _, s in ipairs(sensors) do
    local srep, sctx = rep, ctx
    local gp = groupPath(s.cfg)
    if gp then srep, sctx = groupScope(gp, rep) end
    tasks[#tasks + 1] = function()
      local ok, err = pcall(s.driver.read, s.st, srep, sctx)
      if not ok then rep.flags["error:" .. s.id] = true; util.err(s.id, err) end
    end
  end
  local states = {}
  for i, a in ipairs(actuators) do
    tasks[#tasks + 1] = function()
      local ok, v = pcall(a.driver.read, a.st, rep, ctx)
      states[i] = ok and v or nil
    end
  end
  if #tasks > 0 then parallel.waitForAll(table.unpack(tasks)) end

  if #actuators > 0 then
    actual = combine(states, #actuators)
    if actual == desired then
      switchFault = nil
    elseif not switchFault or util.now() - lastApply > 60000 then
      -- changed behind our back (or still failing): re-apply, at most once a minute when failing
      applySwitch()
    end
  else
    actual = nil
    if not desired then rep.flags.cannot_switch = true end
  end
  if switchFault then rep.flags.switch_mismatch = true end

  local now = util.now()
  if rep.active then lastActive = now end
  rep.active_recent = (now - lastActive) < (profile.active_window or 60) * 1000
  -- buffers keep draining for a while after a switch-off; only complain after a grace period
  local grace = math.max(30, 3 * interval) * 1000
  if not desired and rep.active and now - lastSwitchAt > grace then rep.flags.still_running = true end

  rep.desired, rep.actual = desired, actual
  if profile.collect then
    local ok, err = pcall(profile.collect, ctx, rep)
    if not ok then rep.flags["error:collect"] = true; util.err("collect", err) end
  end

  if not rep.state then
    if switchFault or rep.flags.switch_mismatch then rep.state = "fault"
    else
      for f in pairs(rep.flags) do
        if f:find("^missing:") or f:find("^error:") or f:find("^driver:") then rep.state = "fault"; break end
      end
    end
    rep.state = rep.state or (not desired and "off") or (rep.active_recent and "running") or "idle"
  end
  return rep
end

local function sendReport()
  local rep = collect()
  local flags = {}
  for f in pairs(rep.flags) do flags[#flags + 1] = f end
  table.sort(flags)
  local body = {
    label = label, state = rep.state, gen = counters.gen, counters = rep.counters,
    gauges = rep.gauges, flags = flags, desired = desired, actual = actual,
    up = math.floor((util.now() - startedAt) / 1000),
    notes = next(problems.why or {}) and problems.why or nil,
  }
  if rep.groups then
    body.gc, body.gg = {}, {}
    for path, gr in pairs(rep.groups) do body.gc[path], body.gg[path] = gr.counters, gr.gauges end
  end
  lastReport = body
  if countersDirty then
    local ok, err = store.save(COUNTERS, counters)
    if ok then countersDirty = false else util.err("saving counters:", err) end
  end
  if hubId then net.send(hubId, "REPORT", body) end
  os.queueEvent("fm_report")
end

---------------------------------------------------------------- loops

local function handle(msg)
  local b = msg.b
  if msg.t == "WELCOME" and b.role == "hub" then
    if hubId ~= msg.f then
      hubId = msg.f
      cfg.hub = hubId
      store.save(CONFIG, cfg)
    end
    welcomed, lastHub = true, util.now()
    if b.interval then interval = b.interval end
    if b.code and b.code ~= codeVersion and codeVersion ~= "dev" then
      util.info("new code version available, rebooting to update")
      sleep(math.random() * 10) -- spread the downloads
      os.reboot()
    end
    if b.desired ~= nil and b.desired ~= desired then setDesired(b.desired, "welcome")
    elseif b.desired ~= nil then applySwitch() end
  elseif msg.f == hubId then
    lastHub = util.now()
    if msg.t == "SET" and b.desired ~= nil then
      setDesired(b.desired, b.why or "hub")
    elseif msg.t == "REBOOT" then
      sleep(math.random() * 5)
      os.reboot()
    elseif msg.t == "PING" then
      net.send(hubId, "HELLO", helloBody())
    end
  end
end

local function netLoop()
  while true do
    local _, sender, env, proto = os.pullEvent("rednet_message")
    local msg = net.fromEvent(sender, env, proto)
    if msg then
      local ok, err = pcall(handle, msg)
      if not ok then util.err("handling", msg.t, err) end
    end
  end
end

local function helloLoop()
  local wait = 3
  while true do
    if not welcomed then
      if hubId then net.send(hubId, "HELLO", helloBody()) else net.broadcast("HELLO", helloBody()) end
      sleep(wait)
      wait = math.min(wait * 2, 30)
    else
      -- the hub re-welcomes on unknown REPORTs, so a long silence means it is gone
      if lastHub and util.now() - lastHub > 120000 then welcomed = false; wait = 3 end
      sleep(10)
    end
  end
end

local function reportLoop()
  while true do
    local ok, err = pcall(sendReport)
    if not ok then util.err("report:", err) end
    sleep(interval)
  end
end

-- Sensors that need more than one reading per report (energy detectors) sample every tick.
local function sampleLoop()
  while true do
    local any = false
    for _, s in ipairs(sensors) do
      if s.driver.sample then
        any = true
        local ok, err = pcall(s.driver.sample, s.st)
        if not ok then util.err(s.id, err) end
      end
    end
    sleep(any and 0.05 or 1)
  end
end

-- Rebuild drivers when peripherals come and go (debounced).
local function watchLoop()
  local timer
  while true do
    local ev, a = os.pullEvent()
    if ev == "peripheral" or ev == "peripheral_detach" then
      timer = os.startTimer(2)
    elseif ev == "timer" and a == timer then
      timer = nil
      rebuild()
      applySwitch()
    end
  end
end

local function screenLoop()
  screen.run({
    label = label,
    profile = profile,
    get = function()
      return {
        report = lastReport, desired = desired, actual = actual, hubId = hubId,
        lastHub = lastHub, welcomed = welcomed, fault = switchFault,
      }
    end,
  })
end

---------------------------------------------------------------- start

term.clear(); term.setCursorPos(1, 1)
print(("fm agent #%d  %s"):format(os.getComputerID(), label))
print(("profile %s  code %s"):format(profileName, codeVersion:sub(1, 8)))
do
  local w, h = term.getSize()
  util.setLogTarget(window.create(term.current(), 1, 3, w, h - 2))
end
rebuild()
applySwitch()

local loops = { netLoop, helloLoop, reportLoop, watchLoop, sampleLoop }
if profile.screen ~= false then loops[#loops + 1] = screenLoop end
parallel.waitForAny(table.unpack(loops))
