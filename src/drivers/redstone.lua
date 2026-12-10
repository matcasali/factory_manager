-- Actuator: redstone, from the computer's own sides or a CC Redstone Relay.
--
-- Config:
--   relay       = nil (computer sides) | "auto" | "redstone_relay_0"
--   sides       = "free" (computer sides with no peripheral) | "all" | { "back", ... }
--   signal_when = "off"  emit a signal to STOP the factory (default; most machines
--                        pause on a redstone signal)
--               | "on"   emit a signal to RUN it
--   strength    = 15
--
-- The relay is assumed to expose the same methods as the redstone API
-- (setAnalogOutput/getAnalogOutput(side, ...)), as documented for CC:Tweaked 1.114+.
-- Readback is the output we set, not the machine's real state; the agent's
-- still_running check catches a machine that ignores the signal.

local util = require("lib.util")

local D = { kind = "actuator", name = "redstone" }

local SIDES = { "top", "bottom", "left", "right", "front", "back" }

function D.isRelay(n) return peripheral.hasType(n, "redstone_relay") end

function D.probe(name, ctx)
  if D.isRelay(name) then return { relay = name, sides = "all" } end
end

function D.init(cfg, ctx)
  local relay
  if cfg.relay then
    relay = util.findName(D.isRelay, cfg.relay)
    if not relay then return nil, "redstone relay " .. tostring(cfg.relay) .. " not found" end
  end
  local sides = cfg.sides or (relay and "all" or "free")
  if sides == "all" then
    sides = SIDES
  elseif sides == "free" then
    local free = {}
    for _, s in ipairs(SIDES) do if not peripheral.isPresent(s) then free[#free + 1] = s end end
    sides = free
  end
  if #sides == 0 then return nil, "no redstone sides available" end
  local strength = cfg.strength or 15
  local onLevel, offLevel = 0, strength
  if cfg.signal_when == "on" then onLevel, offLevel = strength, 0 end
  return { relay = relay, sides = sides, on = onLevel, off = offLevel, uses = { relay } }
end

local function setOut(st, side, level)
  if st.relay then return util.call(st.relay, "setAnalogOutput", side, level) end
  return pcall(redstone.setAnalogOutput, side, level)
end

local function getOut(st, side)
  if st.relay then return util.get(st.relay, "getAnalogOutput", side) end
  local ok, v = pcall(redstone.getAnalogOutput, side)
  return ok and v or nil
end

function D.apply(st, on, ctx)
  local level = on and st.on or st.off
  for _, side in ipairs(st.sides) do
    local ok, err = setOut(st, side, level)
    if not ok then return nil, err end
  end
  return true
end

function D.read(st, rep, ctx)
  local v = getOut(st, st.sides[1])
  if v == nil then
    if st.relay then ctx.flag(rep, "missing:" .. st.relay) end
    return nil
  end
  if v == st.on then return true end
  if v == st.off then return false end
  return nil
end

return D
