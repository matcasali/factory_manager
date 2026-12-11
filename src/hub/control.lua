-- Desired state: manual/group/master switches, stock rules, load shedding.
-- effective(m) = master on AND every ancestor group on AND module on
--                AND (no rule covers it OR some covering rule needs more)
--                AND not shed
local util = require("lib.util")
local store = require("lib.store")
local net = require("lib.net")
local R = require("hub.registry")

local CT = {}
local SW_FILE, RULE_FILE = "/fm/state/switches", "/fm/state/rules"
local H

function CT.init(hub)
  H = hub
  H.switches = store.load(SW_FILE, {})
  H.rules = store.load(RULE_FILE, {})
  H.shed = { level = 0, cutoff = nil, t = 0 }
  H.power = {}
  H.me = {}
end

function CT.saveSwitches() store.save(SW_FILE, H.switches) end
function CT.saveRules() store.save(RULE_FILE, H.rules) end

local function inPowerGroup(m)
  local g = H.cfg.power and H.cfg.power.group
  return g and (m.label == g or m.label:sub(1, #g + 1) == g .. "/")
end

function CT.isShed(m)
  return H.shed.cutoff ~= nil and R.priority(m) < 100 and not inPowerGroup(m) and R.priority(m) <= H.shed.cutoff
end

function CT.compute(m)
  if H.switches.master == false then return false, "master" end
  for _, a in ipairs(util.ancestors(m.label)) do
    if H.switches[a] == false then return false, "group:" .. a end
  end
  if H.switches[m.label] == false then return false, "manual" end
  local covered, need = false, false
  for key in pairs(m.produces or {}) do
    local r = H.rules[key]
    if r then
      covered = true
      if r.need ~= false then need = true end
    end
  end
  if covered and not need then return false, "rule" end
  if CT.isShed(m) then return false, "shed" end
  return true, covered and "rule" or "on"
end

function CT.sendSet(m)
  if not m.id then return end
  m.lastSet = util.now()
  net.send(m.id, "SET", { desired = m.desired, why = m.why })
end

-- Recompute every module; send SET where the effective state changed.
function CT.recompute()
  local now = util.now()
  for _, m in pairs(H.modules) do
    local d, why = CT.compute(m)
    if d ~= m.desired then
      m.desired = d
      if d then m.onSince = now end
      H.dirty = true
      if m.status ~= "offline" then CT.sendSet(m) end
    end
    m.why = why
  end
end

-- Resend SET to agents that report a different desired state (lost message, reboot).
function CT.reconcile(now)
  for _, m in pairs(H.modules) do
    if m.status ~= "offline" and m.status ~= "stale" and m.agentDesired ~= nil
      and m.desired ~= nil and m.agentDesired ~= m.desired and now - (m.lastSet or 0) > 15000 then
      CT.sendSet(m)
    end
  end
end

---------------------------------------------------------------- switches

function CT.setSwitch(path, on)
  if on then H.switches[path] = nil else H.switches[path] = false end
  CT.saveSwitches()
  CT.recompute()
end

function CT.switchOn(path) return H.switches[path] ~= false end

---------------------------------------------------------------- ME bridge

function CT.bridge()
  local pref = H.cfg.me_bridge
  if not pref then return nil end
  return util.findName(function(n)
    return util.typeMatches(n, "me_?bridge") or (util.hasMethod(n, "getCraftingCPUs") and util.hasMethod(n, "getItem"))
  end, pref)
end

-- Amount of one resource in ME, or nil if unknown (bridge missing/offline).
-- ASSUMPTION: getItem/getFluid/getChemical({name=...}) return a table with
-- `count` (AP 0.8) or `amount` (older AP), and nil when the resource is absent.
local GETTER = { item = "getItem", fluid = "getFluid", chem = "getChemical" }
function CT.meAmount(bridge, key)
  local kind, name = key:match("^(%w+):(.+)$")
  local method = GETTER[kind]
  if not method then return nil end
  local ok, res = util.call(bridge, method, { name = name })
  if not ok then return nil end
  if type(res) == "table" then return tonumber(res.count or res.amount) or 0 end
  return 0
end

function CT.rulesTick()
  local b = CT.bridge()
  if not b then return end
  local online = util.get(b, "isOnline")
  if online == false then return end
  local changed = false
  for key, r in pairs(H.rules) do
    local amt = CT.meAmount(b, key)
    if amt then
      r.amt, r.t = amt, util.now()
      local before = r.need
      if amt < r.low then r.need = true elseif amt >= r.high then r.need = false end
      if r.need ~= before then
        changed = true
        H.event("info", nil, ("rule %s: %s (%s, keep %s-%s)"):format(util.shortKey(key),
          r.need and "producing" or "stock full, holding", util.fmt(amt), util.fmt(r.low), util.fmt(r.high)))
      end
    end
  end
  if changed then CT.saveRules(); CT.recompute() end
end

-- Base-wide numbers from the hub's own bridge (cheap single calls, no item scans).
-- Storage getter names vary between AP versions; whichever exist are used.
-- The bridge gives AE2's own figures in AE (AP 0.8.2a passes IEnergyService
-- getStoredPower / getMaxStoredPower / getAvgPowerUsage through unchanged, checked in
-- the jar); they are kept here in FE, like every other power figure.
function CT.meTick()
  local b = CT.bridge()
  H.me = {}
  if not b then return end
  local k = tonumber(H.cfg.power and H.cfg.power.ae_to_fe) or 2
  local function fe(v) return type(v) == "number" and v * k or nil end
  H.me.online = util.get(b, "isOnline")
  H.me.energy = fe(util.get(b, "getStoredEnergy"))
  H.me.energy_max = fe(util.get(b, "getEnergyCapacity"))
  H.me.usage = fe(util.get(b, "getEnergyUsage")) -- FE/t
  for _, pair in ipairs({ { "items_total", "getTotalItemStorage" }, { "items_used", "getUsedItemStorage" },
    { "fluids_total", "getTotalFluidStorage" }, { "fluids_used", "getUsedFluidStorage" } }) do
    if util.hasMethod(b, pair[2]) then H.me[pair[1]] = util.get(b, pair[2]) end
  end
end

---------------------------------------------------------------- power and shedding

function CT.powerTick(now)
  local e, max = 0, 0
  if H.cfg.power and H.cfg.power.use_me then
    e, max = H.me.energy or 0, H.me.energy_max or 0
  else
    for _, m in pairs(H.modules) do
      if inPowerGroup(m) and m.status ~= "offline" and m.gauges then
        e = e + (m.gauges.energy or 0)
        max = max + (m.gauges.energy_max or 0)
      end
    end
  end
  local p = H.power
  if max <= 0 then H.power = {}; return end
  if p.e and p.t and now > p.t then
    local inst = (e - p.e) / ((now - p.t) / 50) -- FE/t
    local a = 1 - math.exp(-((now - p.t) / 1000) / 60)
    p.rate = (p.rate or inst) + a * (inst - (p.rate or inst))
  end
  p.e, p.max, p.t, p.frac = e, max, now, e / max
  if p.rate and p.rate < -1 and e > max * 0.001 then p.eta = -(e / p.rate) / 20
  elseif p.rate and p.rate > 1 and e < max * 0.999 then p.eta = (max - e) / p.rate / 20
  else p.eta = nil end
  H.power = p
  CT.shedTick(now)
end

local function tiers()
  local set, list = {}, {}
  for _, m in pairs(H.modules) do
    local pr = R.priority(m)
    if pr < 100 and not inPowerGroup(m) and not set[pr] then set[pr] = true; list[#list + 1] = pr end
  end
  table.sort(list)
  return list
end

function CT.shedTick(now)
  local cfg, s, frac = H.cfg.shed, H.shed, H.power.frac
  if not cfg or not cfg.enabled or not frac then return end
  if now - s.t < cfg.step * 1000 then return end
  local t = tiers()
  local before = s.level
  if frac < cfg.low and s.level < #t then s.level = s.level + 1
  elseif frac > cfg.high and s.level > 0 then s.level = s.level - 1 end
  if s.level ~= before then
    s.t = now
    s.cutoff = s.level > 0 and t[s.level] or nil
    H.event(s.level > before and "warn" or "info", nil,
      s.cutoff and ("load shedding: priority <= %d off (power %d%%)"):format(s.cutoff, math.floor(frac * 100))
        or ("load shedding ended (power %d%%)"):format(math.floor(frac * 100)))
    CT.recompute()
  end
end

return CT
