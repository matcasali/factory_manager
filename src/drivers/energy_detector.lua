-- Sensor: Advanced Peripherals Energy Detector as a flow meter.
-- Reads getTransferRate() (FE/t) and integrates it into a monotonic counter.
--
-- Config:
--   detector = "auto" | name
--   counter  = "fe:in"      counter key (use "fe:out" for a generator's output, etc.)
--   active   = true         count a non-zero flow as "the factory is working"
--
-- Assumption: getTransferRate() is the rate over the last tick in FE/t. Sampling it
-- every few seconds and multiplying by elapsed ticks is an estimate, not an exact
-- total; it is accurate for steady loads and noisy for bursty ones.

local util = require("lib.util")

local D = { kind = "sensor", name = "energy_detector" }

function D.isDetector(n)
  return util.typeMatches(n, "energy") and util.hasMethod(n, "getTransferRate")
    and util.hasMethod(n, "setTransferRateLimit")
end

function D.probe(name, ctx)
  if D.isDetector(name) then return { detector = name } end
end

function D.init(cfg, ctx)
  local det = util.findName(D.isDetector, cfg.detector)
  if not det then return nil, "no energy detector" end
  local counter = cfg.counter or "fe:in"
  return {
    det = det, counter = counter, gaugeKey = counter:gsub("^fe:", "fe_") .. "_rate",
    active = cfg.active ~= false, last = nil, uses = { det },
  }
end

function D.read(st, rep, ctx)
  local rate, err = util.get(st.det, "getTransferRate")
  if type(rate) ~= "number" then ctx.flag(rep, "missing:" .. st.det); ctx.debug(err); return end
  local now = ctx.now()
  if st.last then
    -- cap the gap so a long pause (chunk unload) doesn't invent energy
    local ticks = math.min((now - st.last) / 50, 20 * 60)
    if rate > 0 then ctx.add(st.counter, rate * ticks) end
  end
  st.last = now
  ctx.gauge(rep, st.gaugeKey, rate)
  if st.active and rate > 0 then ctx.active(rep) end
end

return D
