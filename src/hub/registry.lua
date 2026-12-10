-- Module registry: identity, counters -> rates and 1-hour history, liveness, alerts.
local util = require("lib.util")
local store = require("lib.store")

local R = {}
local REG_FILE, HIST_FILE = "/fm/state/registry", "/fm/state/history"
local HIST_LEN = 60 -- one-minute buckets

local H -- hub state, set by init

local function minuteOf(ms) return math.floor(ms / 60000) end

function R.init(hub)
  H = hub
  local saved = store.load(REG_FILE, {})
  local hist = store.load(HIST_FILE, {})
  for label, m in pairs(saved) do
    m.session = false
    m.alerts = m.alerts or {}
    m.hist = hist[label] and hist[label].h or {}
    m.hmin = hist[label] and hist[label].m or minuteOf(util.now())
    m.rate = {}
    H.modules[label] = m
  end
end

local PERSIST = { "label", "group", "name", "id", "profile", "code", "priority", "prioOverride", "produces",
  "primary", "interval", "first", "lastSeen", "gen", "counters", "desired", "why", "usual", "lastOut", "onSince" }

function R.save()
  local out, hist = {}, {}
  for label, m in pairs(H.modules) do
    local r = {}
    for _, k in ipairs(PERSIST) do r[k] = m[k] end
    out[label] = r
  end
  local ok, err = store.save(REG_FILE, out)
  if not ok then util.err("registry save:", err) end
end

function R.saveHistory()
  local hist = {}
  for label, m in pairs(H.modules) do hist[label] = { m = m.hmin, h = m.hist } end
  local ok, err = store.save(HIST_FILE, hist)
  if not ok then util.err("history save:", err) end
end

---------------------------------------------------------------- module records

function R.get(label) return H.modules[label] end

function R.ensure(label, id)
  local m = H.modules[label]
  if not m then
    local g, n = util.splitLabel(label)
    m = {
      label = label, group = g, name = n, id = id, first = util.now(), lastSeen = 0,
      counters = {}, rate = {}, hist = {}, hmin = minuteOf(util.now()), produces = {},
      alerts = {}, flags = {}, gauges = {}, priority = 50, session = false,
    }
    H.modules[label] = m
    H.event("info", label, "new module registered (computer #" .. tostring(id) .. ")")
    H.dirty = true
  end
  if id and m.id ~= id then
    if m.id and m.lastSeen and util.now() - m.lastSeen < 30000 then
      H.event("warn", label, ("label used by two computers: #%s and #%s"):format(m.id, id))
    end
    m.id = id
  end
  return m
end

function R.forget(label)
  H.modules[label] = nil
  H.dirty = true
end

function R.priority(m) return m.prioOverride or m.priority or 50 end

function R.hello(m, b)
  m.profile, m.code = b.profile, b.code
  m.sensors, m.switches = b.sensors, b.switches
  m.priority = tonumber(b.priority) or 50
  m.primary = b.primary
  m.interval = tonumber(b.interval) or 5
  m.agentDesired = b.desired
  if type(b.produces) == "table" then
    for _, item in ipairs(b.produces) do
      local key = item:find(":.*:") and item or ("item:" .. item)
      m.produces[key] = true
    end
  end
end

---------------------------------------------------------------- history

-- Shift every series so that the last slot is minute `now`.
function R.roll(m, nowMin)
  local shift = nowMin - (m.hmin or nowMin)
  if shift <= 0 then return end
  for k, s in pairs(m.hist) do
    if shift >= HIST_LEN then
      for i = 1, HIST_LEN do s[i] = 0 end
    else
      for i = 1, HIST_LEN do s[i] = s[i + shift] or 0 end
    end
  end
  m.hmin = nowMin
end

local function series(m, key)
  local s = m.hist[key]
  if not s then
    s = {}
    for i = 1, HIST_LEN do s[i] = 0 end
    m.hist[key] = s
  end
  return s
end

function R.hourTotal(m, key)
  local s, t = m.hist[key], 0
  if s then for i = 1, HIST_LEN do t = t + (s[i] or 0) end end
  return t
end

-- Average per minute over the last n full minutes (excluding the current one).
function R.recentRate(m, key, n)
  local s, t = m.hist[key], 0
  if not s then return 0 end
  for i = HIST_LEN - n, HIST_LEN - 1 do t = t + (s[i] or 0) end
  return t / n
end

local function isOutput(key) return key:find("^item:") or key:find("^fluid:") or key:find("^chem:") end

function R.primary(m)
  if m.primary and m.hist[m.primary] then return m.primary end
  local best, bestV
  for k in pairs(m.hist) do
    if isOutput(k) then
      local v = R.hourTotal(m, k)
      if not bestV or v > bestV then best, bestV = k, v end
    end
  end
  if best then return best end
  for k in pairs(m.hist) do if k:find("^fe:") then return k end end
end

---------------------------------------------------------------- reports

local TAU_RATE = 120 -- seconds, EMA for the "now" rate

function R.report(m, b, now)
  local dt = m.lastSeen and m.lastSeen > 0 and (now - m.lastSeen) / 1000 or nil
  m.lastSeen = now
  m.state = b.state
  m.flags = type(b.flags) == "table" and b.flags or {}
  m.gauges = type(b.gauges) == "table" and b.gauges or {}
  m.agentDesired, m.actual = b.desired, b.actual
  m.up = b.up

  local nowMin = minuteOf(now)
  R.roll(m, nowMin)
  local rebase = (b.gen ~= m.gen)
  if rebase and m.gen then H.event("info", m.label, "counters reset (new series)") end
  m.gen = b.gen

  local alpha = dt and (1 - math.exp(-dt / TAU_RATE)) or 1
  for key, v in pairs(type(b.counters) == "table" and b.counters or {}) do
    if type(v) == "number" then
      local c = m.counters[key]
      local d = 0
      if c and not rebase then
        d = v - c
        if d < 0 then d = 0 end -- went backwards (lost save on the agent): rebase silently
      end
      m.counters[key] = v
      if d > 0 then
        local s = series(m, key)
        s[HIST_LEN] = (s[HIST_LEN] or 0) + d
        if isOutput(key) then
          m.lastOut = now
          if not m.produces[key] then m.produces[key] = true; H.dirty = true end
        end
      else
        series(m, key)
      end
      if dt and dt > 0 then
        local inst = d / dt * 60
        m.rate[key] = (m.rate[key] or inst) + alpha * (inst - (m.rate[key] or inst))
      end
    end
  end
end

-- Called once a minute: long-term "usual" output rate for low-rate detection.
function R.minuteTick(now)
  local nowMin = minuteOf(now)
  for _, m in pairs(H.modules) do
    R.roll(m, nowMin)
    local p = R.primary(m)
    if p and m.desired and m.state == "running" then
      local r10 = R.recentRate(m, p, 10)
      -- ~6 h time constant
      m.usual = m.usual and (m.usual + (r10 - m.usual) / 360) or r10
    end
  end
end

---------------------------------------------------------------- liveness and alerts

function R.status(m, now)
  local iv = (m.interval or 5) * 1000
  local age = now - (m.lastSeen or 0)
  if age > iv * H.cfg.offline_after + 2000 then return "offline" end
  if age > iv * H.cfg.stale_after + 2000 then return "stale" end
  return m.state or "idle"
end

local FAULT_FLAGS = { switch_mismatch = true, still_running = true }
local function flagSeverity(f)
  if FAULT_FLAGS[f] or f:find("^missing:") or f:find("^error:") or f:find("^driver:") then return 2 end
  return 1
end

local FLAG_TEXT = {
  output_full = "output buffer full", export_blocked = "ME is not accepting output",
  no_power = "out of power", no_input = "input empty", me_offline = "ME bridge offline",
  me_error = "ME import errors", cannot_switch = "no switch configured, cannot turn off",
  switch_mismatch = "switch did not take the desired state", still_running = "still producing while switched off",
  transfer_blocked = "destination tank is not accepting fluid",
}

local function wanted(m, now)
  local want = {}
  local st = R.status(m, now)
  local hc = H.cfg.health
  if st == "offline" then
    want.offline = { 2, "offline for " .. util.fmtDur((now - (m.lastSeen or 0)) / 1000) }
    return want, st
  end
  if st == "stale" then want.stale = { 1, "no report for " .. util.fmtDur((now - m.lastSeen) / 1000) } end
  for _, f in ipairs(m.flags or {}) do
    want["flag:" .. f] = { flagSeverity(f), FLAG_TEXT[f] or f }
  end
  if m.desired and st ~= "off" then
    local onFor = (now - (m.onSince or now)) / 60000
    local p = R.primary(m)
    if p and isOutput(p) and onFor >= hc.no_output_min
      and now - (m.lastOut or 0) > hc.no_output_min * 60000 then
      want.no_output = { 1, "no output for " .. util.fmtDur((now - (m.lastOut or m.onSince or now)) / 1000) }
    end
    if p and m.usual and m.usual > 0 and onFor >= hc.min_runtime_min then
      local r10 = R.recentRate(m, p, 10)
      if r10 < m.usual * hc.low_rate_frac then
        want.low_rate = { 1, ("rate %s/m, usually %s/m"):format(util.fmt(r10), util.fmt(m.usual)) }
      end
    end
  end
  if m.agentDesired ~= nil and m.desired ~= nil and m.agentDesired ~= m.desired
    and now - (m.lastSet or 0) > 30000 then
    want.not_following = { 1, "agent ignores the desired state" }
  end
  return want, st
end

-- Debounced: an alert must be seen twice to raise and missed twice to clear.
function R.evalAlerts(m, now)
  local want, st = wanted(m, now)
  m.status = st
  for k, w in pairs(want) do
    local a = m.alerts[k]
    if not a then a = { n = 0, since = now }; m.alerts[k] = a end
    a.sev, a.text, a.miss = w[1], w[2], 0
    a.n = a.n + 1
    if a.n == 2 then
      a.raised = true
      H.event(a.sev >= 2 and "fault" or "warn", m.label, a.text)
    end
  end
  for k, a in pairs(m.alerts) do
    if not want[k] then
      a.miss = (a.miss or 0) + 1
      if a.miss >= 2 then
        m.alerts[k] = nil
        if a.raised then H.event("recover", m.label, "recovered: " .. (a.text or k)) end
      end
    end
  end
end

function R.severity(m)
  local s = 0
  for _, a in pairs(m.alerts) do if a.raised and a.sev > s then s = a.sev end end
  return s
end

function R.alertTexts(m)
  local out = {}
  for _, a in pairs(m.alerts) do if a.raised then out[#out + 1] = a.text end end
  table.sort(out)
  return out
end

R.HIST_LEN = HIST_LEN
return R
