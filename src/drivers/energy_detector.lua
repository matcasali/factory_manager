-- Sensor: Advanced Peripherals Energy Detector as a flow meter.
-- Integrates the flow into a monotonic counter (FE).
--
-- Config:
--   detector = "auto" | name
--   counter  = "fe:out"     counter key, seen from the power network: "fe:out" = taken out of
--                           it (consumers, the default), "fe:in" = put into it (generators)
--   active   = true         count a non-zero flow as "the factory is working"
--
-- getTransferRate() is the FE that went through in the single previous tick: each tick
-- the detector stores what it passed since the last tick and starts again from 0
-- (AP 0.8.2a BaseDetectorEntity.handleTick / AbstractStorageProxy.getAndResetTransfered,
-- checked in the jar). It is a plain field read, not a main-thread call, so it is cheap.
--
-- One reading per report is one tick out of ~100, and machines that draw in bursts (or
-- a network that delivers unevenly) make that tick unrepresentative; reports land at
-- about the same point of a regular pattern each time, so the error does not average
-- out. So the agent calls D.sample every tick, and read() uses the mean of those
-- samples times the ticks elapsed.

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
  local counter = cfg.counter or "fe:out"
  return {
    det = det, counter = counter, gaugeKey = counter:gsub("^fe:", "fe_") .. "_rate",
    active = cfg.active ~= false, last = nil, uses = { det }, sum = 0, n = 0,
  }
end

-- Called every tick by the agent.
function D.sample(st)
  local ok, r = pcall(peripheral.call, st.det, "getTransferRate")
  if ok and type(r) == "number" then st.sum = st.sum + r; st.n = st.n + 1 end
end

function D.read(st, rep, ctx)
  local rate, err = util.get(st.det, "getTransferRate")
  if type(rate) ~= "number" then ctx.flag(rep, "missing:" .. st.det); ctx.debug(err); return end
  -- mean FE/t since the last read; a single reading only if nothing was sampled
  local avg = st.n > 0 and st.sum / st.n or rate
  st.sum, st.n = 0, 0
  local now = ctx.now()
  if st.last then
    -- cap the gap so a long pause (chunk unload) doesn't invent energy
    local ticks = math.min((now - st.last) / 50, 20 * 60)
    if avg > 0 then ctx.add(st.counter, avg * ticks) end
  end
  st.last = now
  ctx.gauge(rep, st.gaugeKey, avg)
  if st.active and avg > 0 then ctx.active(rep) end
end

return D
