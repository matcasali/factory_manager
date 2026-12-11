-- Factory hub: registry, rates, desired state, rules, load shedding, code server,
-- snapshots for views. Runs from /fm/code like everything else.
package.path = "/fm/code/?.lua;/fm/code/?/init.lua;" .. package.path

local util = require("lib.util")
local store = require("lib.store")
local net = require("lib.net")
local sha = require("lib.sha256")
local R = require("hub.registry")
local CT = require("hub.control")
local CMD = require("hub.commands")
local CS = require("hub.codeserver")

local CONFIG, SETTINGS = "/fm/config", "/fm/hub_settings.lua"

---------------------------------------------------------------- config

local okSelf, selfErr = sha.selftest()
if not okSelf then error("sha256 self-test failed: " .. selfErr, 0) end

local cfg = store.load(CONFIG)
if not cfg or not cfg.secret then
  local seed = {}
  for i = 1, 32 do seed[i] = tostring(os.epoch("utc")) .. tostring(os.clock()) .. tostring(math.random()) .. tostring({}) end
  cfg = { role = "hub", secret = sha.hex(table.concat(seed)) }
  store.save(CONFIG, cfg)
  print("Generated a new network secret.")
end

if not fs.exists(SETTINGS) then fs.copy("/fm/code/hub/settings_default.lua", SETTINGS) end
local defaults = dofile("/fm/code/hub/settings_default.lua")
local okS, userSettings = pcall(dofile, SETTINGS)
if not okS then print("Error in " .. SETTINGS .. ": " .. tostring(userSettings)); userSettings = {} end
local settings = util.merge(defaults, userSettings or {})

---------------------------------------------------------------- hub state

local H = {
  cfg = settings, secret = cfg.secret, modules = {}, events = {}, subs = {},
  dirty = false, top = {}, later_ = {},
}

function H.later(sec, fn) H.later_[#H.later_ + 1] = { t = util.now() + sec * 1000, fn = fn } end

function H.event(kind, label, text)
  local e = { t = util.now(), kind = kind, label = label, text = text }
  H.events[#H.events + 1] = e
  if #H.events > 50 then table.remove(H.events, 1) end
  local logf = (kind == "fault" and util.err) or (kind == "warn" and util.warn) or util.info
  logf((label and (label .. ": ") or "") .. text)
  if next(H.subs) then
    local env = net.pack("EVENT", e)
    for id in pairs(H.subs) do net.sendEnv(id, env) end
  end
end

R.init(H)
CT.init(H)
CMD.init(H)
CS.init(H)
H.code = CS

net.init(cfg.secret)
local modem, merr = net.openModem(cfg.modem)
if not modem then error(merr, 0) end

---------------------------------------------------------------- terminal layout

local W, Hh = term.getSize()
local native = term.current()
local headWin = window.create(native, 1, 1, W, 1)
local logWin = window.create(native, 1, 2, W, Hh - 3)
local inWin = window.create(native, 1, Hh - 1, W, 2)
util.setLogTarget(logWin)
native.clear()

local function drawHead()
  local on, total = 0, 0
  for _, m in pairs(H.modules) do
    total = total + 1
    if m.status ~= "offline" then on = on + 1 end
  end
  headWin.setBackgroundColour(colours.grey)
  headWin.setTextColour(colours.white)
  headWin.clear()
  headWin.setCursorPos(1, 1)
  local p = H.power.frac and (" pwr " .. math.floor(H.power.frac * 100) .. "%") or ""
  local s = ("HUB #%d  %d/%d online%s  views %d  rej %d"):format(os.getComputerID(), on, total, p,
    util.count(H.subs), net.stats.rejected)
  if #s > W then
    s = ("#%d %d/%d on%s v%d r%d"):format(os.getComputerID(), on, total, p, util.count(H.subs), net.stats.rejected)
  end
  if util.logOffset > 0 then
    local tag = " [log -" .. util.logOffset .. " PgDn]"
    s = util.trunc(s, math.max(0, W - #tag)) .. tag
  end
  headWin.write(util.trunc(s, W))
end

-- PgUp / PgDn and the mouse wheel scroll the log back and forth.
local function scrollLoop()
  while true do
    local ev, a = os.pullEvent()
    local _, lh = logWin.getSize()
    local step
    if ev == "key" and a == keys.pageUp then step = lh - 1
    elseif ev == "key" and a == keys.pageDown then step = -(lh - 1)
    elseif ev == "mouse_scroll" then step = -a * 3 end
    if step then
      util.scrollLog(step)
      drawHead()
    end
  end
end

---------------------------------------------------------------- snapshots for views

local function gaugesView(g)
  local out = {}
  for k, v in pairs(g or {}) do
    if type(v) == "number" then out[k] = v end
  end
  return out
end

local function topKeys(t, n)
  local keys = util.sortedKeys(t, function(a, b) return t[a] > t[b] end)
  local out = {}
  for i = 1, math.min(n, #keys) do out[keys[i]] = t[keys[i]] end
  return out
end

-- Last-report rates for the keys a view shows (0 when nothing moved last report).
local function nowOf(inst, r, h)
  local out = {}
  for _, t in ipairs({ r, h }) do
    for k in pairs(t) do out[k] = (inst or {})[k] or 0 end
  end
  return out
end

function H.buildState()
  local now = util.now()
  local mods, online = {}, 0
  for label, m in pairs(H.modules) do
    if m.status ~= "offline" then online = online + 1 end
    local hour, rate = {}, {}
    for k in pairs(m.hist) do
      local t = R.hourTotal(m, k)
      if t > 0 then hour[k] = t end
      if (m.rate[k] or 0) > 0.01 then rate[k] = m.rate[k] end
    end
    local covered = {}
    for key in pairs(m.produces or {}) do if H.rules[key] then covered[#covered + 1] = key end end
    local r, h = topKeys(rate, 8), topKeys(hour, 8)
    mods[label] = {
      g = m.group, n = m.name, id = m.id, st = m.status or "offline", d = m.desired, a = m.actual,
      ad = m.agentDesired, why = m.why, pr = R.priority(m), prim = R.primary(m),
      r = r, h = h, i = nowOf(m.inst, r, h), ga = gaugesView(m.gauges), fl = m.flags,
      al = R.alertTexts(m), sev = R.severity(m), ago = m.lastSeen and math.floor((now - m.lastSeen) / 1000),
      rules = covered, profile = m.profile, up = m.up,
    }
  end
  local rules = {}
  for k, r in pairs(H.rules) do rules[k] = { low = r.low, high = r.high, amt = r.amt, need = r.need } end
  local ev = {}
  for i = math.max(1, #H.events - 19), #H.events do ev[#ev + 1] = H.events[i] end
  local groups = {}
  for path, nd in pairs(R.groupTree(now)) do
    local own = {}
    for k in pairs(nd.own) do own[#own + 1] = k end
    table.sort(own)
    local rate = {}
    for k, v in pairs(nd.rate) do if v > 0.01 then rate[k] = v end end
    groups[path] = {
      n = nd.n, run = nd.run, idle = nd.idle, off = nd.off, bad = nd.bad, warn = nd.warn,
      r = topKeys(rate, 8), h = topKeys(nd.hour, 8), own = own, ga = nd.gauges, prim = nd.prim,
      fe = nd.rate["fe:out"], kids = nd.kids, mods = nd.mods,
    }
    -- keep what is measured for the group itself even if it is not in the top 8
    for _, k in ipairs(own) do
      groups[path].r[k], groups[path].h[k] = rate[k], nd.hour[k]
    end
    groups[path].i = nowOf(nd.inst, groups[path].r, groups[path].h)
  end
  return {
    t = now, hub = os.getComputerID(), modules = mods, switches = H.switches, power = H.power,
    shed = { level = H.shed.level, cutoff = H.shed.cutoff }, me = H.me, rules = rules, top = H.top,
    events = ev, online = online, total = util.count(H.modules), groups = groups,
  }
end

function H.buildHist()
  local out = {}
  for label, m in pairs(H.modules) do
    local p = R.primary(m)
    out[label] = p and m.hist[p] or nil
  end
  local nodes, gout = R.groupTree(util.now()), {}
  for path, nd in pairs(nodes) do
    if nd.prim then gout[path] = R.groupSeries(nodes, path, nd.prim) end
  end
  return { series = out, groups = gout }
end

local function computeTop()
  local tot = {}
  local function add(rec)
    for k in pairs(rec.hist) do
      if k:find("^item:") or k:find("^fluid:") or k:find("^chem:") then
        tot[k] = (tot[k] or 0) + R.hourTotal(rec, k)
      end
    end
  end
  for _, m in pairs(H.modules) do add(m) end
  for _, srcs in pairs(H.gsrc) do for _, r in pairs(srcs) do add(r) end end
  for k, v in pairs(tot) do if v <= 0 then tot[k] = nil end end
  H.top = topKeys(tot, 6)
end

-- Embedded views get the model directly instead of over the network.
local localClients = {}
local function publish(withHist)
  local state = (next(H.subs) or #localClients > 0) and H.buildState()
  if not state then return end
  local hist = withHist and H.buildHist()
  if next(H.subs) then
    local env = net.pack("STATE", state)
    for id in pairs(H.subs) do net.sendEnv(id, env) end
    if hist then
      local henv = net.pack("HIST", hist)
      for id in pairs(H.subs) do net.sendEnv(id, henv) end
    end
  end
  for _, c in ipairs(localClients) do c.push(state, hist) end
end

---------------------------------------------------------------- message handling

local jobs = {}

local function welcome(m)
  m.session = true
  net.send(m.id, "WELCOME", {
    role = "hub", desired = m.desired, interval = settings.report_interval,
    code = CS.version("agent"),
  })
end

local function handle(msg)
  local b, now = msg.b, util.now()
  if msg.t == "HELLO" and b.role == "agent" and type(b.label) == "string" then
    local m = R.ensure(b.label, msg.f)
    R.hello(m, b)
    if m.desired == nil then CT.recompute() end
    welcome(m)
    H.dirty = true
  elseif msg.t == "REPORT" and type(b.label) == "string" then
    local m = R.get(b.label)
    if not m then
      m = R.ensure(b.label, msg.f)
      net.send(msg.f, "PING", {})
    elseif m.id ~= msg.f then
      R.ensure(b.label, msg.f)
    end
    local wasOffline = m.status == "offline"
    R.report(m, b, now)
    if m.desired == nil then CT.recompute() end
    if not m.session then welcome(m) end
    if wasOffline then
      m.status = R.status(m, now)
      CT.sendSet(m)
    end
  elseif (msg.t == "ACK" or msg.t == "FAULT") and type(b.label) == "string" then
    local m = R.get(b.label)
    if m then
      m.agentDesired, m.actual = b.desired, b.actual
      if msg.t == "FAULT" then H.event("fault", m.label, "switch failed: " .. tostring(b.err)) end
    end
  elseif msg.t == "SUB" then
    local fresh = not H.subs[msg.f]
    H.subs[msg.f] = now + 180000
    if fresh then util.info("view #" .. msg.f .. " subscribed (" .. tostring(b.kind) .. ")") end
    net.send(msg.f, "WELCOME", { role = "hub", code = CS.version("view") })
    jobs[#jobs + 1] = { kind = "publish" }
    os.queueEvent("fm_job")
  elseif msg.t == "CMD" and type(b.line) == "string" then
    jobs[#jobs + 1] = { kind = "cmd", from = msg.f, rid = b.rid, line = b.line, user = b.user }
    os.queueEvent("fm_job")
  elseif msg.t == "CODE_REQ" then
    CS.handleRequest(msg)
  end
end

local function netLoop()
  while true do
    local _, sender, env, proto = os.pullEvent("rednet_message")
    if proto == net.FILE_PROTOCOL then
      CS.handleFile(sender, env)
    else
      local msg = net.fromEvent(sender, env, proto)
      if msg then
        local ok, err = pcall(handle, msg)
        if not ok then util.err("handle " .. tostring(msg.t) .. ":", err) end
      end
    end
  end
end

-- Commands and anything that may wait (peripherals, HTTP) run here, off the net loop.
local function jobLoop()
  while true do
    os.pullEvent("fm_job")
    while #jobs > 0 do
      local j = table.remove(jobs, 1)
      if j.kind == "cmd" then
        local lines = CMD.exec(j.line, { src = "remote", from = j.from, user = j.user })
        net.send(j.from, "RESULT", { rid = j.rid, lines = lines })
        publish(false)
      elseif j.kind == "publish" then
        publish(true)
      end
    end
  end
end

local function tickLoop()
  local n = 0
  local lastMinute = math.floor(util.now() / 60000)
  while true do
    local now = util.now()
    for _, m in pairs(H.modules) do R.evalAlerts(m, now) end
    CT.reconcile(now)
    if n % 6 == 0 then CT.meTick() end
    CT.powerTick(now)
    if n % math.max(1, math.floor(settings.rules_interval / 5)) == 0 then CT.rulesTick() end
    local minute = math.floor(now / 60000)
    if minute ~= lastMinute then
      lastMinute = minute
      R.minuteTick(now)
      computeTop()
      publish(true)
    else
      publish(false)
    end
    for id, exp in pairs(H.subs) do if exp < now then H.subs[id] = nil end end
    if H.dirty and n % 12 == 0 then R.save(); H.dirty = false end
    if n % 60 == 0 then R.saveHistory() end
    for i = #H.later_, 1, -1 do
      local l = H.later_[i]
      if l.t <= now then table.remove(H.later_, i); pcall(l.fn) end
    end
    drawHead()
    n = n + 1
    sleep(settings.view_interval or 5)
  end
end

local function shellLoop()
  local hist = {}
  while true do
    local old = term.redirect(inWin)
    inWin.setBackgroundColour(colours.black)
    inWin.clear()
    inWin.setCursorPos(1, 1)
    inWin.setTextColour(colours.cyan)
    inWin.write("hub> ")
    inWin.setTextColour(colours.white)
    local ok, line = pcall(read, nil, hist)
    term.redirect(old)
    if not ok then error(line, 0) end -- Ctrl+T
    if line and line ~= "" then
      hist[#hist + 1] = line
      if util.logOffset > 0 then util.scrollLog(-util.logOffset) end
      util.log("I", "> " .. line)
      for _, l in ipairs(CMD.exec(line, { src = "terminal", user = "terminal" })) do util.log(" ", l) end
      publish(false)
    end
  end
end

---------------------------------------------------------------- embedded views

local loops = { netLoop, jobLoop, tickLoop, shellLoop, scrollLoop }

local function localClient(kind)
  local c = { model = nil, hist = {}, ghist = {}, connected = true, hub = os.getComputerID(), kind = kind }
  function c.push(state, hist)
    c.model = state
    if hist then c.hist, c.ghist = hist.series, hist.groups or {} end
    os.queueEvent("fm_model")
  end
  function c.command(line, user)
    local lines = CMD.exec(line, { src = "local", user = user or kind })
    publish(false)
    return lines
  end
  function c.loop() while true do os.pullEvent("fm_never") end end
  localClients[#localClients + 1] = c
  return c
end

for kind, on in pairs(settings.embed or {}) do
  if on then
    local ok, view = pcall(require, "views." .. kind)
    if ok and view.run then
      local c = localClient(kind)
      loops[#loops + 1] = function()
        local ok2, err = pcall(view.run, c)
        util.err("embedded " .. kind .. " stopped:", err)
        while true do os.pullEvent("fm_never") end
      end
    else
      util.err("cannot embed view " .. kind .. ": " .. tostring(view))
    end
  end
end

-- Events also go to embedded views (chat toasts etc.).
local baseEvent = H.event
function H.event(kind, label, text)
  baseEvent(kind, label, text)
  if #localClients > 0 then os.queueEvent("fm_event", { t = util.now(), kind = kind, label = label, text = text }) end
end

---------------------------------------------------------------- start

drawHead()
util.info(("hub #%d starting, modem %s"):format(os.getComputerID(), modem))
CS.scan()
CT.recompute()
-- ask every known agent to say hello, so a rebooted hub repopulates quickly
for _, m in pairs(H.modules) do if m.id then net.send(m.id, "PING", {}) end end
parallel.waitForAny(table.unpack(loops))
