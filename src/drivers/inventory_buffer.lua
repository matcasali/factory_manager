-- Sensor: fill level of a plain inventory (no ME export).
--
-- Config:
--   target = name
--   role   = "output" (flag output_full when every slot is taken)
--          | "input"  (flag no_input when empty)
--   count  = false     true: also count items as they appear (for output chests that
--                      players empty by hand; counts increases only, so it undercounts
--                      if someone removes items between reads)
--
-- Fill is measured in occupied slots, which needs one list() call. Measuring by
-- stack limits would cost a getItemLimit call per slot.

local util = require("lib.util")

local D = { kind = "sensor", name = "inventory_buffer" }

-- Discovery: inventories matching profile.discover_inventories that nobody claimed.
function D.probe(name, ctx)
  local pats = ctx.profile.discover_inventories
  if not pats or not peripheral.hasType(name, "inventory") then return nil end
  for _, pat in ipairs(pats) do
    if util.typeMatches(name, pat) then return { target = name, role = "output" } end
  end
end

function D.init(cfg, ctx)
  if not cfg.target or not peripheral.isPresent(cfg.target) then return nil, "inventory " .. tostring(cfg.target) .. " not found" end
  return { target = cfg.target, role = cfg.role or "output", count = cfg.count, prev = nil, uses = { cfg.target } }
end

function D.read(st, rep, ctx)
  local list = util.get(st.target, "list")
  if not list then ctx.flag(rep, "missing:" .. st.target); return end
  local occupied, totals = 0, {}
  for _, it in pairs(list) do
    occupied = occupied + 1
    totals[it.name] = (totals[it.name] or 0) + it.count
  end
  local size = util.get(st.target, "size") or 0
  if size > 0 then ctx.gaugeMax(rep, "buffer_fill", occupied / size) end
  if st.role == "output" and size > 0 and occupied >= size then ctx.flag(rep, "output_full") end
  if st.role == "input" and occupied == 0 then ctx.flag(rep, "no_input") end
  if st.count then
    if st.prev then
      for name, n in pairs(totals) do
        local d = n - (st.prev[name] or 0)
        if d > 0 then ctx.add("item:" .. name, d); ctx.active(rep) end
      end
    end
    st.prev = totals
  end
end

return D
