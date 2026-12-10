-- Actuator: switch Mekanism machines through their redstone-control mode.
-- On  = on_mode  (default "DISABLED": ignore redstone, always run)
-- Off = off_mode (default "HIGH": run only with a signal; with no signal present the
--                 machine stops)
--
-- Config:
--   machines = "all" | { "mekanism:enrichment_chamber_0", ... }
--   on_mode, off_mode
--
-- UNVERIFIED: the mode strings. Mekanism's RedstoneControl enum is DISABLED, HIGH,
-- LOW, PULSE; CC exposes enums by name. Check in game with
--   lua> peripheral.call("<machine>", "getRedstoneMode")
-- and adjust on_mode/off_mode if it prints something else (e.g. "IGNORED").
-- Requires that no real redstone signal reaches the machine.

local util = require("lib.util")

local D = { kind = "actuator", name = "mek_redstone_mode" }

function D.isMachine(n)
  return util.hasMethod(n, "setRedstoneMode") and util.hasMethod(n, "getRedstoneMode")
end

function D.probe(name, ctx)
  if D.isMachine(name) then return { machines = "all" } end
end

function D.init(cfg, ctx)
  local machines = cfg.machines or "all"
  if machines == "all" then machines = util.findAll(D.isMachine) end
  if #machines == 0 then return nil, "no Mekanism machines with redstone control" end
  return {
    machines = machines, on = cfg.on_mode or "DISABLED", off = cfg.off_mode or "HIGH",
    uses = util.copy(machines),
  }
end

function D.apply(st, on, ctx)
  local mode, firstErr = on and st.on or st.off, nil
  for _, m in ipairs(st.machines) do
    local ok, err = util.call(m, "setRedstoneMode", mode)
    if not ok then firstErr = firstErr or (m .. ": " .. tostring(err)) end
  end
  if firstErr then return nil, firstErr end
  return true
end

function D.read(st, rep, ctx)
  local ons, offs = 0, 0
  for _, m in ipairs(st.machines) do
    local mode = util.get(m, "getRedstoneMode")
    if mode == nil then ctx.flag(rep, "missing:" .. m)
    elseif tostring(mode):upper() == st.on:upper() then ons = ons + 1
    elseif tostring(mode):upper() == st.off:upper() then offs = offs + 1 end
  end
  if ons == #st.machines then return true end
  if offs == #st.machines then return false end
  return nil
end

return D
