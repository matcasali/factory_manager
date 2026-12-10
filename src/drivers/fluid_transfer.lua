-- Sensor: move fluid from one tank to another and count what moved (e.g. a farm's XP
-- buffer -> an ender tank). Like me_import for items, but tank to tank, no ME needed.
-- Both blocks must be on the computer's wired network.
--
-- Config:
--   from    = name            source tank (anything with tanks(): a tank, the farm's own collector...)
--   to      = name            destination (e.g. the ender tank)
--   fluids  = nil | { "id", ... }   only these fluids (default: whatever is in `from`)
--   limit   = nil | mB        most to move per fluid per report (default: as much as fits)
--   counter = nil | key       counter key (default "fluid:<fluid id>")
--
-- Gauges: fluid_moved (mB moved this report), source_mb (mB left in `from`).
-- Flags: transfer_blocked when `from` has fluid but nothing moved (destination full or
-- refusing that fluid).
--
-- CC:Tweaked fluid_storage: tanks() -> { { name, amount }, ... };
-- pushFluid(toName [, limit [, fluidName]]) -> mB moved.

local util = require("lib.util")

local D = { kind = "sensor", name = "fluid_transfer" }

function D.init(cfg, ctx)
  for _, k in ipairs({ "from", "to" }) do
    if not cfg[k] or not peripheral.isPresent(cfg[k]) then return nil, k .. " " .. tostring(cfg[k]) .. " not found" end
  end
  if not util.hasMethod(cfg.from, "pushFluid") then return nil, cfg.from .. " has no pushFluid() (not a fluid_storage)" end
  return { from = cfg.from, to = cfg.to, fluids = cfg.fluids, limit = cfg.limit, counter = cfg.counter, uses = { cfg.from, cfg.to } }
end

function D.read(st, rep, ctx)
  local tanks = util.get(st.from, "tanks")
  if type(tanks) ~= "table" then ctx.flag(rep, "missing:" .. st.from); return end
  local present, left = {}, 0
  for _, t in pairs(tanks) do
    if t.name and (t.amount or 0) > 0 then
      present[t.name] = (present[t.name] or 0) + t.amount
      left = left + t.amount
    end
  end
  local names = st.fluids or util.sortedKeys(present)
  local moved = 0
  for _, name in ipairs(names) do
    if present[name] then
      local ok, n = util.call(st.from, "pushFluid", st.to, st.limit, name)
      if not ok then
        if not peripheral.isPresent(st.to) then ctx.flag(rep, "missing:" .. st.to) end
        ctx.debug("fluid_transfer", name, n)
      elseif type(n) == "number" and n > 0 then
        ctx.add(st.counter or ("fluid:" .. name), n)
        moved = moved + n
      end
    end
  end
  ctx.gauge(rep, "fluid_moved", moved)
  ctx.gauge(rep, "source_mb", left - moved)
  if moved > 0 then ctx.active(rep) end
  if left > 0 and moved == 0 then ctx.flag(rep, "transfer_blocked") end
end

return D
