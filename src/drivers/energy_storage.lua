-- Sensor: anything with getEnergy/getEnergyCapacity (CC generic energy_storage,
-- Powah cells, Mekanism cubes and machines, Create Additions accumulators...).
-- Sums into gauges energy / energy_max and raises no_power when nearly empty.
--
-- Config:
--   target = name            (required unless discovered)
--   low    = 0.01            fraction below which no_power is raised (false = never)

local util = require("lib.util")

local D = { kind = "sensor", name = "energy_storage" }

function D.isStorage(n)
  return util.hasMethod(n, "getEnergy") and util.hasMethod(n, "getEnergyCapacity")
end

function D.probe(name, ctx)
  if D.isStorage(name) then return { target = name } end
end

function D.init(cfg, ctx)
  local t = util.findName(D.isStorage, cfg.target)
  if not t then return nil, "energy storage " .. tostring(cfg.target) .. " not found" end
  return { target = t, low = cfg.low == nil and 0.01 or cfg.low, uses = { t } }
end

function D.read(st, rep, ctx)
  local e = util.get(st.target, "getEnergy")
  local cap = util.get(st.target, "getEnergyCapacity")
  if type(e) ~= "number" or type(cap) ~= "number" then ctx.flag(rep, "missing:" .. st.target); return end
  ctx.gauge(rep, "energy", e)
  ctx.gauge(rep, "energy_max", cap)
  if st.low and cap > 0 and e / cap < st.low then ctx.flag(rep, "no_power") end
end

return D
