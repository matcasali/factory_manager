-- Actuator: cut a factory's power with an Energy Detector's transfer limit.
-- Off = setTransferRateLimit(0). On = restore the limit it had before (remembered on
-- disk, so a reboot while off still knows what to restore).
--
-- Config:
--   detector = "auto" | name
--   on_limit = nil | number   explicit FE/t limit when on (default: the limit found
--                             at first start, or getMaxTransferRate() if that was 0)
--
-- The limit is stored in the block, so it survives chunk unloads.

local util = require("lib.util")
local store = require("lib.store")
local det = require("drivers.energy_detector")

local D = { kind = "actuator", name = "power_gate" }

function D.init(cfg, ctx)
  local name = util.findName(det.isDetector, cfg.detector)
  if not name then return nil, "no energy detector for power_gate" end
  local file = "/fm/state/gate_" .. name:gsub("[^%w_]", "_")
  local onLimit = cfg.on_limit or store.load(file)
  if not onLimit then
    local cur = util.get(name, "getTransferRateLimit")
    if type(cur) == "number" and cur > 0 then
      onLimit = cur
    else
      onLimit = util.get(name, "getMaxTransferRate")
    end
    if type(onLimit) ~= "number" or onLimit <= 0 then return nil, "cannot determine on_limit for " .. name end
    store.save(file, onLimit)
  end
  return { det = name, onLimit = onLimit, uses = { name } }
end

function D.apply(st, on, ctx)
  local ok, err = util.call(st.det, "setTransferRateLimit", on and st.onLimit or 0)
  if not ok then return nil, err end
  return true
end

function D.read(st, rep, ctx)
  local lim = util.get(st.det, "getTransferRateLimit")
  if type(lim) ~= "number" then ctx.flag(rep, "missing:" .. st.det); return nil end
  return lim > 0
end

return D
