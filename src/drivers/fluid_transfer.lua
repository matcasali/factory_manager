-- Sensor: move fluid from one tank to another and count what moved (e.g. a farm's XP
-- buffer -> an ender tank). Both blocks must be on the computer's wired network.
-- Works with any fluid blocks: lib.fluids picks how (source pushes, destination pulls,
-- or through the ME Bridge when neither can).
--
-- Config:
--   from    = name            source (a tank, a Mekanism tank, the farm's own collector...)
--   to      = name            destination (e.g. the ender tank)
--   fluids  = nil | { "id", ... }   only these fluids (default: whatever is in `from`)
--   limit   = nil | mB        most to move per fluid per report (default: as much as fits)
--   counter = nil | key       counter key (default "fluid:<fluid id>")
--   bridge  = "auto" | name   ME Bridge, only used when neither block can push or pull
--
-- Gauges: fluid_moved (mB moved this report), source_mb (mB left in `from`).
-- Flags: transfer_blocked when `from` has fluid but nothing moved (destination full or
-- refusing that fluid).

local util = require("lib.util")
local fluids = require("lib.fluids")

local D = { kind = "sensor", name = "fluid_transfer" }

function D.init(cfg, ctx)
  for _, k in ipairs({ "from", "to" }) do
    if not cfg[k] or not peripheral.isPresent(cfg[k]) then return nil, k .. " " .. tostring(cfg[k]) .. " not found" end
  end
  if not util.isFluidHolder(cfg.from) then return nil, cfg.from .. " is not a fluid tank" end
  local mover = fluids.new(cfg.from, cfg.to, cfg.bridge)
  local route = fluids.route(mover)
  if not route then
    return nil, ("neither %s nor %s can move fluid by itself, and there is no ME Bridge"):format(cfg.from, cfg.to)
  end
  ctx.debug("fluid_transfer", cfg.from, "->", cfg.to, "via", route)
  return { mover = mover, from = cfg.from, to = cfg.to, fluids = cfg.fluids, limit = cfg.limit, counter = cfg.counter,
    uses = { cfg.from, cfg.to } }
end

function D.read(st, rep, ctx)
  local list = util.fluidsIn(st.from)
  if not list then ctx.flag(rep, "missing:" .. st.from); return end
  local present, left = {}, 0
  for _, t in ipairs(list) do
    if t.amount > 0 then
      present[t.name] = (present[t.name] or 0) + t.amount
      left = left + t.amount
    end
  end
  local names = st.fluids or util.sortedKeys(present)
  local moved = 0
  for _, name in ipairs(names) do
    if present[name] then
      local n, err = fluids.move(st.mover, name, st.limit)
      if not n then
        if not peripheral.isPresent(st.to) then ctx.flag(rep, "missing:" .. st.to) end
        ctx.debug("fluid_transfer", name, err)
      elseif n > 0 then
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
