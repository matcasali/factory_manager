-- Sensor: per-factory production meter.
-- Empties an output buffer into ME through the factory's own ME Bridge and counts
-- what moved. Because each factory meters its own buffer, several factories can
-- make the same item and still be counted separately.
--
-- Config:
--   from      = "minecraft:barrel_0"   item buffer (peripheral name on the wired network)
--   bridge    = "auto" | name          ME Bridge (default: first one found)
--   items     = nil | { "minecraft:iron_ingot", "minecraft:blaze_*", ... }
--               nil: list() the buffer and import every item name found in it.
--               Exact ids are imported directly (no list() call). Entries with * are
--               wildcards, matched against what list() finds.
--   exclude   = nil | { "minecraft:blaze_rod", "minecraft:blaze_*", ... }
--               leave these in the buffer (another agent sharing the buffer counts them)
--   fluid_from = tank name, fluids = nil | { "minecraft:water" }   (optional)
--   chem_from  = tank name, chemicals = { "mekanism:hydrogen" }     (optional, names required)
--
-- AP 0.8.1a (checked in its jar): importItem / importFluid / importChemical all take
-- (target peripheral name, filter table) and return the amount moved; a filter
-- without `amount` moves everything that matches. The bridge finds the target by its
-- network name, so the tank or barrel must be on the same wired network.

local util = require("lib.util")

local D = { kind = "sensor", name = "me_import" }

local function IMPORT_ARGS(target, filter) return target, filter end

function D.isBridge(n)
  return util.typeMatches(n, "me_?bridge")
    or (util.hasMethod(n, "importItem") and util.hasMethod(n, "getCraftingCPUs") and util.hasMethod(n, "getCells"))
end

-- Discovery: inventories whose type matches profile.discover_buffers (default {"barrel"})
-- become metered output buffers when an ME Bridge is present.
function D.probe(name, ctx)
  local pats = ctx.profile.discover_buffers
  if not pats or not peripheral.hasType(name, "inventory") then return nil end
  local bridge = util.findName(D.isBridge)
  if not bridge then return nil end
  for _, pat in ipairs(pats) do
    if util.typeMatches(name, pat) then return { from = name, bridge = bridge } end
  end
end

-- "minecraft:blaze_*" -> "^minecraft:blaze_.*$" (only * is special)
local function toPattern(s) return "^" .. s:gsub("[%^%$%(%)%%%.%[%]%+%-%?]", "%%%0"):gsub("%*", ".*") .. "$" end

local function compile(list)
  if not list then return nil end
  local exact, pats = {}, {}
  for _, s in ipairs(list) do
    if s:find("*", 1, true) then pats[#pats + 1] = toPattern(s) else exact[s] = true end
  end
  return { list = list, exact = exact, pats = pats, wild = #pats > 0 }
end

local function matches(f, name)
  if f.exact[name] then return true end
  for _, p in ipairs(f.pats) do if name:find(p) then return true end end
  return false
end

function D.init(cfg, ctx)
  local bridge = util.findName(D.isBridge, cfg.bridge)
  if not bridge then return nil, "no ME Bridge" end
  -- `from` naming a tank (no item slots) means fluid_from
  if cfg.from and not cfg.fluid_from and peripheral.isPresent(cfg.from)
    and not util.hasMethod(cfg.from, "list") and util.isFluidHolder(cfg.from) then
    ctx.log("me_import: " .. cfg.from .. " is a tank, importing its fluid")
    cfg = util.merge(cfg, { fluid_from = cfg.from })
    cfg.from = nil
  end
  if not cfg.from and not cfg.fluid_from and not cfg.chem_from then return nil, "me_import needs from/fluid_from/chem_from" end
  for _, k in ipairs({ "from", "fluid_from", "chem_from" }) do
    if cfg[k] and not peripheral.isPresent(cfg[k]) then return nil, k .. " " .. cfg[k] .. " not found" end
  end
  return {
    bridge = bridge, from = cfg.from, items = compile(cfg.items), exclude = compile(cfg.exclude),
    fluid_from = cfg.fluid_from, fluids = cfg.fluids,
    chem_from = cfg.chem_from, chemicals = cfg.chemicals,
    uses = { cfg.from, cfg.fluid_from, cfg.chem_from },
  }
end

local METHOD = { item = "importItem", fluid = "importFluid", chem = "importChemical" }

-- Most calls per item/fluid per report. Sources can cap one call (a Mekanism tank gives
-- at most its tier's output, e.g. 16000 mB for an elite tank), so keep asking while
-- each call still moves something.
local MAX_CALLS = 32

local function importOnce(st, kind, target, name)
  local ok, moved, err = util.call(st.bridge, METHOD[kind], IMPORT_ARGS(target, { name = name }))
  if not ok then return nil, moved end
  if type(moved) ~= "number" then return nil, err or "no count returned" end
  return moved
end

local function import(st, kind, target, name)
  local total = 0
  for _ = 1, MAX_CALLS do
    local moved, err = importOnce(st, kind, target, name)
    if not moved then
      if total > 0 then return total end
      return nil, err
    end
    total = total + moved
    if moved <= 0 then break end
  end
  return total
end

local function meter(st, rep, ctx, kind, target, names)
  local total, failed = 0, false
  for _, n in ipairs(names) do
    local moved, err = import(st, kind, target, n)
    if moved then
      if moved > 0 then
        ctx.add(kind .. ":" .. n, moved)
        total = total + moved
      end
    else
      failed = true
      ctx.debug("me_import", kind, n, err)
    end
  end
  if failed then ctx.flag(rep, "me_error") end
  return total
end

function D.read(st, rep, ctx)
  local online = util.get(st.bridge, "isOnline")
  if online == false then ctx.flag(rep, "me_offline"); return end

  if st.from then
    -- mine = slots holding items this sensor should move; occupied = all used slots
    local names, mine, occupied, size = {}, 0, 0, nil
    if st.items and not st.items.wild and not st.exclude then
      names = st.items.list
    else
      local list = util.get(st.from, "list")
      if not list then ctx.flag(rep, "missing:" .. st.from); return end
      local seen = {}
      for _, it in pairs(list) do
        occupied = occupied + 1
        local want = (not st.items or matches(st.items, it.name)) and not (st.exclude and matches(st.exclude, it.name))
        if want then
          mine = mine + 1
          if not seen[it.name] then seen[it.name] = true; names[#names + 1] = it.name end
        end
      end
      if occupied > 0 then size = util.get(st.from, "size") end
    end
    local moved = meter(st, rep, ctx, "item", st.from, names)
    if moved > 0 then ctx.active(rep) end
    if mine > 0 and moved == 0 then ctx.flag(rep, "export_blocked") end
    if size and occupied >= size and (mine == 0 or moved == 0) then ctx.flag(rep, "output_full") end
  end

  if st.fluid_from then
    local names = st.fluids
    if not names then
      names = {}
      local list = util.fluidsIn(st.fluid_from)
      if not list then ctx.flag(rep, "missing:" .. st.fluid_from); return end
      for _, t in ipairs(list) do if t.amount > 0 then names[#names + 1] = t.name end end
    end
    if meter(st, rep, ctx, "fluid", st.fluid_from, names) > 0 then ctx.active(rep) end
  end

  if st.chem_from and st.chemicals then
    if meter(st, rep, ctx, "chem", st.chem_from, st.chemicals) > 0 then ctx.active(rep) end
  end
end

return D
