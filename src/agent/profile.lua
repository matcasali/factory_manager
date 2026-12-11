-- Profile loading (label -> merged profile table) and driver instantiation.
local util = require("lib.util")

local P = {}
P.ROOT = "/fm/code/profiles/"

local SENSOR_DISCOVERY = { "me_import", "energy_detector", "energy_storage", "inventory_buffer" }

local function loadFile(path)
  local fn, err = loadfile(path, "t", setmetatable({}, { __index = _ENV }))
  if not fn then return nil, err end
  local ok, t = pcall(fn)
  if not ok then return nil, t end
  if type(t) ~= "table" then return nil, path .. " did not return a table" end
  return t
end

-- sensors entries and switch replace wholesale; other tables deep-merge.
local function mergeProfile(parent, child)
  local r = util.merge(parent, {})
  for k, v in pairs(child) do
    if k == "sensors" then
      r.sensors = r.sensors or {}
      for name, s in pairs(v) do r.sensors[name] = s or nil end
    elseif k == "switch" then
      r.switch = v
    elseif k ~= "extends" then
      if type(v) == "table" and type(r[k]) == "table" and v[1] == nil then
        r[k] = util.merge(r[k], v)
      else
        r[k] = v
      end
    end
  end
  return r
end

function P.resolveName(label)
  if fs.exists(P.ROOT .. label .. ".lua") then return label end
  local anc = util.ancestors(label)
  for i = #anc, 1, -1 do
    local n = anc[i] .. "/_group"
    if fs.exists(P.ROOT .. n .. ".lua") then return n end
  end
  return "default"
end

function P.load(name, depth)
  depth = depth or 0
  if depth > 8 then error("profile extends chain too deep at " .. name, 0) end
  local t, err = loadFile(P.ROOT .. name .. ".lua")
  if not t then error("profile " .. name .. ": " .. tostring(err), 0) end
  local parent = t.extends
  if parent == nil and name ~= "default" then parent = "default" end
  if parent then return mergeProfile(P.load(parent, depth + 1), t) end
  return mergeProfile({}, t)
end

local drivers = {}
function P.driver(name)
  if drivers[name] then return drivers[name] end
  local ok, d = pcall(require, "drivers." .. tostring(name))
  if not ok then return nil, d end
  drivers[name] = d
  return d
end

local function instantiate(id, cfg, ctx, out, problems, claimed)
  local d, err = P.driver(cfg.driver)
  if not d then
    local f = "driver:" .. tostring(cfg.driver)
    problems[#problems + 1] = f
    problems.why[f] = "no driver called " .. tostring(cfg.driver)
    util.err(id, err)
    return
  end
  local ok, st, ierr = pcall(d.init, cfg, ctx)
  if not ok or not st then
    local f = "missing:" .. id
    problems[#problems + 1] = f
    problems.why[f] = id .. ": " .. tostring(ok and ierr or st)
    util.warn(id, ok and ierr or st)
    return
  end
  for _, n in pairs(st.uses or {}) do claimed[n] = true end
  out[#out + 1] = { id = id, driver = d, st = st, cfg = cfg }
end

-- Auto-pick actuators: relays, then Mekanism machines, then the computer's free sides.
local function autoSwitch(ctx, out, problems)
  local rs = P.driver("redstone")
  local relays = util.findAll(rs.isRelay)
  if #relays > 0 then
    for _, r in ipairs(relays) do instantiate("switch:" .. r, { driver = "redstone", relay = r }, ctx, out, problems, {}) end
    return
  end
  local mek = P.driver("mek_redstone_mode")
  if #util.findAll(mek.isMachine) > 0 then
    instantiate("switch:mekanism", { driver = "mek_redstone_mode", machines = "all" }, ctx, out, problems, {})
    return
  end
  instantiate("switch:computer", { driver = "redstone", sides = "free" }, ctx, out, problems, {})
end

-- Returns sensors (list), actuators (list), problems (list of flag names; problems.why
-- maps a flag to the reason, shown on the hub instead of the bare flag).
function P.build(profile, ctx)
  local sensors, actuators, problems, claimed = {}, {}, { why = {} }, {}

  for _, id in ipairs(util.sortedKeys(profile.sensors or {})) do
    local cfg = profile.sensors[id]
    if cfg then instantiate(id, cfg, ctx, sensors, problems, claimed) end
  end

  if profile.discover then
    for _, name in ipairs(util.findAll(function() return true end)) do
      if not claimed[name] and not peripheral.hasType(name, "modem") and not peripheral.hasType(name, "monitor") then
        for _, dn in ipairs(SENSOR_DISCOVERY) do
          local d = P.driver(dn)
          local ok, cfg = pcall(d.probe, name, ctx)
          if ok and cfg then
            cfg.driver = dn
            instantiate(dn .. ":" .. name, cfg, ctx, sensors, problems, claimed)
            break
          end
        end
      end
    end
  end

  local sw = profile.switch
  if sw and (sw.driver == "auto" or sw == "auto") then
    autoSwitch(ctx, actuators, problems)
  elseif type(sw) == "table" then
    local list = sw[1] and sw or { sw }
    for i, cfg in ipairs(list) do instantiate("switch:" .. i, cfg, ctx, actuators, problems, {}) end
  end

  return sensors, actuators, problems
end

return P
