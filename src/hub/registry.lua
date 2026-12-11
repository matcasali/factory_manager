-- Module registry: identity, counters -> rates and 1-hour history, liveness, alerts.
-- Also group sources: counters a factory computer credits to a group (sensors with
-- group = "path"), kept per (group, computer), and the group tree with totals.
local util = require("lib.util")
local store = require("lib.store")

local R = {}
local REG_FILE, HIST_FILE = "/fm/state/registry", "/fm/state/history"
local GRP_FILE, GHIST_FILE = "/fm/state/groups", "/fm/state/ghistory"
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
  -- group sources: path -> label -> record
  H.gsrc = {}
  local gsaved, ghist = store.load(GRP_FILE, {}), store.load(GHIST_FILE, {})
  for path, srcs in pairs(gsaved) do
    for label, r in pairs(srcs) do
      local hh = ghist[path] and ghist[path][label]
      r.hist = hh and hh.h or {}
      r.hmin = hh and hh.m or minuteOf(util.now())
      r.rate, r.gauges = {}, {}
      H.gsrc[path] = H.gsrc[path] or {}
      H.gsrc[path][label] = r
    end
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
  local g = {}
  for path, srcs in pairs(H.gsrc) do
    g[path] = {}
    for label, r in pairs(srcs) do g[path][label] = { counters = r.counters, gen = r.gen, lastSeen = r.lastSeen } end
  end
  ok, err = store.save(GRP_FILE, g)
  if not ok then util.err("groups save:", err) end
end

function R.saveHistory()
  local hist = {}
  for label, m in pairs(H.modules) do hist[label] = { m = m.hmin, h = m.hist } end
  local ok, err = store.save(HIST_FILE, hist)
  if not ok then util.err("history save:", err) end
  local g = {}
  for path, srcs in pairs(H.gsrc) do
    g[path] = {}
    for label, r in pairs(srcs) do g[path][label] = { m = r.hmin, h = r.hist } end
  end
  ok, err = store.save(GHIST_FILE, g)
  if not ok then util.err("group history save:", err) end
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
  for path, srcs in pairs(H.gsrc) do
    srcs[label] = nil
    if not next(srcs) then H.gsrc[path] = nil end
  end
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

-- Turn a report's running totals into minute buckets and a smoothed rate.
-- rec has counters (last seen), hist, hmin, rate, gen, lastSeen. onOut(key) runs
-- for every output key that moved.
local function ingest(rec, counters, gen, now, label, onOut)
  local dt = rec.lastSeen and rec.lastSeen > 0 and (now - rec.lastSeen) / 1000 or nil
  rec.lastSeen = now
  R.roll(rec, minuteOf(now))
  local rebase = (gen ~= rec.gen)
  if rebase and rec.gen and label then H.event("info", label, "counters reset (new series)") end
  rec.gen = gen

  local alpha = dt and (1 - math.exp(-dt / TAU_RATE)) or 1
  for key, v in pairs(type(counters) == "table" and counters or {}) do
    if type(v) == "number" and type(key) == "string" then
      local c = rec.counters[key]
      local d = 0
      if not rebase then
        -- a key this series did not have before started from 0
        d = v - (c or 0)
        if d < 0 then d = 0 end -- went backwards (lost save on the agent): rebase silently
      end
      rec.counters[key] = v
      local sr = series(rec, key)
      if d > 0 then
        sr[HIST_LEN] = (sr[HIST_LEN] or 0) + d
        if onOut and isOutput(key) then onOut(key) end
      end
      if dt and dt > 0 then
        local inst = d / dt * 60
        rec.rate[key] = (rec.rate[key] or inst) + alpha * (inst - (rec.rate[key] or inst))
        rec.inst = rec.inst or {}
        rec.inst[key] = inst -- over the last report only, to see a change at once
      end
    end
  end
end

-- The record for counters `label` credits to group `path`.
function R.gsrc(path, label)
  H.gsrc[path] = H.gsrc[path] or {}
  local r = H.gsrc[path][label]
  if not r then
    r = { counters = {}, hist = {}, hmin = minuteOf(util.now()), rate = {}, gauges = {}, lastSeen = 0 }
    H.gsrc[path][label] = r
    H.dirty = true
  end
  return r
end

function R.report(m, b, now)
  m.state = b.state
  m.flags = type(b.flags) == "table" and b.flags or {}
  m.gauges = type(b.gauges) == "table" and b.gauges or {}
  m.notes = type(b.notes) == "table" and b.notes or nil -- flag -> reason from the agent
  m.agentDesired, m.actual = b.desired, b.actual
  m.up = b.up
  ingest(m, b.counters, b.gen, now, m.label, function(key)
    m.lastOut = now
    if not m.produces[key] then m.produces[key] = true; H.dirty = true end
  end)
  if type(b.gc) == "table" then
    for path, cs in pairs(b.gc) do
      if type(path) == "string" and path ~= "" and type(cs) == "table" then
        local r = R.gsrc(path, m.label)
        ingest(r, cs, b.gen, now, nil, nil)
        local gg = type(b.gg) == "table" and b.gg[path]
        r.gauges = type(gg) == "table" and gg or {}
      end
    end
  end
end

-- Called once a minute: long-term "usual" output rate for low-rate detection.
function R.minuteTick(now)
  local nowMin = minuteOf(now)
  for path, srcs in pairs(H.gsrc) do
    for label, r in pairs(srcs) do
      R.roll(r, nowMin)
      -- a computer that stopped crediting this group (profile changed, forgotten):
      -- drop it once its hour of history has run out
      local any = false
      for k in pairs(r.hist) do if R.hourTotal(r, k) > 0 then any = true; break end end
      if not any and now - (r.lastSeen or 0) > 3600000 then srcs[label] = nil; H.dirty = true end
    end
    if not next(srcs) then H.gsrc[path] = nil end
  end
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

---------------------------------------------------------------- group tree

-- Every group path that has a factory or group counters under it, with totals.
-- For each counter key a group's figure is either what is measured for the group
-- itself (sensors with group = path), or else the sum of everything below it.
-- Returns path -> node { path, parent, depth, mods = {labels}, kids = {paths},
--   n, run, idle, off, bad, warn, rate = {key = per min}, inst = {key = per min, last
--   report}, hour = {key = n},
--   own = {key = true}, gauges = {key = v}, prim }.
function R.groupTree(now)
  local nodes = {}
  local function node(path)
    local nd = nodes[path]
    if nd then return nd end
    local parent = path:match("^(.*)/[^/]+$") or (path ~= "" and "" or nil)
    if parent == "" then parent = nil end
    nd = { path = path, parent = parent, depth = select(2, path:gsub("/", "")), mods = {}, kids = {},
      n = 0, run = 0, idle = 0, off = 0, bad = 0, warn = 0, rate = {}, inst = {}, hour = {}, own = {}, gauges = {} }
    nodes[path] = nd
    if parent then table.insert(node(parent).kids, path) end
    return nd
  end
  for label, m in pairs(H.modules) do
    if m.group and m.group ~= "" then table.insert(node(m.group).mods, label) end
  end
  for path in pairs(H.gsrc) do node(path) end

  -- deepest first, so children are finished before their parent
  local order = {}
  for path in pairs(nodes) do order[#order + 1] = path end
  table.sort(order, function(a, b)
    if nodes[a].depth ~= nodes[b].depth then return nodes[a].depth > nodes[b].depth end
    return a < b
  end)
  for _, path in ipairs(order) do
    local nd = nodes[path]
    local sumR, sumH, sumI = {}, {}, {}
    local function addR(k, v) if v and v > 0 then sumR[k] = (sumR[k] or 0) + v end end
    local function addI(k, v) if v then sumI[k] = (sumI[k] or 0) + v end end
    local function addH(k, v) if v and v > 0 then sumH[k] = (sumH[k] or 0) + v end end
    for _, label in ipairs(nd.mods) do
      local m = H.modules[label]
      local st = m.status or "offline"
      nd.n = nd.n + 1
      if st == "running" then nd.run = nd.run + 1
      elseif st == "idle" then nd.idle = nd.idle + 1
      elseif st == "off" then nd.off = nd.off + 1 end
      local sev = R.severity(m)
      if st == "offline" or st == "fault" or sev >= 2 then nd.bad = nd.bad + 1
      elseif st == "stale" or sev == 1 then nd.warn = nd.warn + 1 end
      for k in pairs(m.hist) do addH(k, R.hourTotal(m, k)) end
      if st ~= "offline" then
        for k, v in pairs(m.rate) do addR(k, v) end
        for k, v in pairs(m.inst or {}) do addI(k, v) end
      end
    end
    for _, kp in ipairs(nd.kids) do
      local kd = nodes[kp]
      for _, f in ipairs({ "n", "run", "idle", "off", "bad", "warn" }) do nd[f] = nd[f] + kd[f] end
      for k, v in pairs(kd.rate) do addR(k, v) end
      for k, v in pairs(kd.inst) do addI(k, v) end
      for k, v in pairs(kd.hour) do addH(k, v) end
    end
    -- measured for the group itself: replaces the sum for that key
    local ownR, ownH, ownI = {}, {}, {}
    for _, r in pairs(H.gsrc[path] or {}) do
      local fresh = now - (r.lastSeen or 0) < 60000
      for k in pairs(r.hist) do
        nd.own[k] = true
        ownH[k] = (ownH[k] or 0) + R.hourTotal(r, k)
        if fresh then
          ownR[k] = (ownR[k] or 0) + (r.rate[k] or 0)
          ownI[k] = (ownI[k] or 0) + ((r.inst or {})[k] or 0)
        end
      end
      if fresh then
        for k, v in pairs(r.gauges or {}) do
          if type(v) == "number" then nd.gauges[k] = (nd.gauges[k] or 0) + v end
        end
      end
    end
    for k in pairs(nd.own) do sumR[k], sumH[k], sumI[k] = ownR[k], ownH[k], ownI[k] end
    nd.rate, nd.hour, nd.inst = sumR, sumH, sumI
    table.sort(nd.mods)
    table.sort(nd.kids)
    -- main output: busiest output over the hour, else power
    local best, bestV
    for k, v in pairs(sumH) do
      if isOutput(k) and (not bestV or v > bestV) then best, bestV = k, v end
    end
    if not best then for k in pairs(sumH) do if k:find("^fe:") then best = k; break end end end
    nd.prim = best
  end
  return nodes
end

-- 60 minute buckets of `key` for a group, with the same own-or-sum rule.
function R.groupSeries(nodes, path, key)
  local out = {}
  for i = 1, HIST_LEN do out[i] = 0 end
  local function add(s) if s then for i = 1, HIST_LEN do out[i] = out[i] + (s[i] or 0) end end end
  local function walk(p)
    local nd = nodes[p]
    if not nd then return end
    if nd.own[key] then
      for _, r in pairs(H.gsrc[p] or {}) do add(r.hist[key]) end
      return
    end
    for _, label in ipairs(nd.mods) do add(H.modules[label].hist[key]) end
    for _, kp in ipairs(nd.kids) do walk(kp) end
  end
  walk(path)
  return out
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
  no_power = "out of power", no_input = "input empty",
  feed_empty = "out of an input item", feed_blocked = "input is not taking items", me_offline = "ME bridge offline",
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
    want["flag:" .. f] = { flagSeverity(f), (m.notes and type(m.notes[f]) == "string" and m.notes[f]) or FLAG_TEXT[f] or f }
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
