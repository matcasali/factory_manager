-- Sensor: fluid level of one tank, through CC:Tweaked's generic fluid_storage peripheral
-- (any block that exposes tanks(): Mekanism tanks, most machines, modded tanks).
--
-- Config:
--   tank     = name                 peripheral name of the tank (required)
--   fluid    = nil | "minecraft:water"   only count this fluid (default: all fluids in it)
--   capacity = nil | mB             tanks() reports amounts, not capacity; give it for a fill %
--   role     = "output"             flag output_full when fill >= high
--            | "input"              flag no_input when fill <= low (or amount is 0 without capacity)
--   low = 0.05, high = 0.95         fractions of capacity
--   gauge    = "tank_fill"          gauge name: fill 0..1 with capacity, else mB
--
-- CC:Tweaked: fluid_storage.tanks() returns a list of { name = "minecraft:water", amount = mB }.
-- Not auto-discovered: almost every machine exposes fluid_storage, so name the tank you mean.

local util = require("lib.util")

local D = { kind = "sensor", name = "tank_level" }

function D.init(cfg, ctx)
  if not cfg.tank or not peripheral.isPresent(cfg.tank) then return nil, "tank " .. tostring(cfg.tank) .. " not found" end
  if not util.isFluidHolder(cfg.tank) then return nil, cfg.tank .. " is not a fluid tank (no tanks() or getStored())" end
  return {
    tank = cfg.tank, fluid = cfg.fluid, capacity = cfg.capacity, role = cfg.role or "output",
    low = cfg.low or 0.05, high = cfg.high or 0.95, gauge = cfg.gauge or "tank_fill",
    uses = { cfg.tank },
  }
end

function D.read(st, rep, ctx)
  local list, cap = util.fluidsIn(st.tank)
  if not list then ctx.flag(rep, "missing:" .. st.tank); return end
  local amount = 0
  for _, t in ipairs(list) do
    if not st.fluid or t.name == st.fluid then amount = amount + t.amount end
  end
  local capacity = st.capacity or cap -- Mekanism tanks report their own size
  if capacity and capacity > 0 then
    local fill = amount / capacity
    ctx.gaugeMax(rep, st.gauge, fill)
    if st.role == "output" and fill >= st.high then ctx.flag(rep, "output_full") end
    if st.role == "input" and fill <= st.low then ctx.flag(rep, "no_input") end
  else
    ctx.gauge(rep, st.gauge, amount)
    if st.role == "input" and amount == 0 then ctx.flag(rep, "no_input") end
  end
end

return D
