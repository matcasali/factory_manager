-- Sensor: keeps a factory's input stocked and counts what it put in as usage.
-- Whatever it moves is counted under use:item:<id>, which the hub shows apart from
-- production (and adds up per group like everything else).
--
-- Config:
--   to      = name            the factory's input: the machine itself or its input chest.
--                             Must be an inventory CC can list (has list()).
--   from    = name | "me"     where the items come from: a chest/barrel on the network, or
--                             "me" for the ME system through the ME Bridge
--   bridge  = "auto" | name   ME Bridge, only with from = "me"
--   items   = { ["minecraft:coal"] = 64, ["minecraft:iron_ore"] = 128 }
--               keep up to this many of each in `to`
--           | { "minecraft:coal", "minecraft:*_ore" }
--               as many as `to` takes
--             Wildcards (*) only with a chest source: ME needs exact ids.
--   to_slot = nil | n         only put items into this slot of `to`
--   limit   = nil | n         most of each item to move per report
--
-- CC (pushItems) and AP 0.8.2a (exportItem(target, {name, count, toSlot}) -> count moved,
-- getItem({name}) -> item table or nil) checked in their jars.
--
-- Nothing is fed while the factory is switched off.
--
-- Gauge: fed (items moved this report).
-- Flags: feed_empty    an item `to` has none of, and the source has none either
--        feed_blocked  below its keep amount, the source has it, but nothing went in

local util = require("lib.util")

local D = { kind = "sensor", name = "feeder" }

local function isBridge(n)
  return util.typeMatches(n, "me_?bridge")
    or (util.hasMethod(n, "exportItem") and util.hasMethod(n, "getItem") and util.hasMethod(n, "getCells"))
end

local function toPattern(s) return "^" .. s:gsub("[%^%$%(%)%%%.%[%]%+%-%?]", "%%%0"):gsub("%*", ".*") .. "$" end

-- items -> list of { id = exact or nil, pat = pattern or nil, keep = n or nil }
local function parseItems(items)
  local out = {}
  local function add(id, keep)
    if id:find("*", 1, true) then out[#out + 1] = { pat = toPattern(id), keep = keep, src = id }
    else out[#out + 1] = { id = id, keep = keep } end
  end
  for k, v in pairs(items) do
    if type(k) == "number" and type(v) == "string" then add(v, nil)
    elseif type(k) == "string" then add(k, (type(v) == "number" and v > 0) and v or nil) end
  end
  table.sort(out, function(a, b) return (a.id or a.src) < (b.id or b.src) end)
  return out
end

function D.init(cfg, ctx)
  if not cfg.to or not peripheral.isPresent(cfg.to) then return nil, "to " .. tostring(cfg.to) .. " not found" end
  if not util.hasMethod(cfg.to, "list") then
    return nil, cfg.to .. " is not an inventory computers can see into (no list())"
  end
  local items = type(cfg.items) == "string" and { cfg.items } or cfg.items
  if type(items) ~= "table" or not next(items) then return nil, "feeder needs items" end
  items = parseItems(items)
  local st = { to = cfg.to, items = items, to_slot = cfg.to_slot, limit = cfg.limit, uses = { cfg.to } }
  if cfg.from == "me" then
    st.bridge = util.findName(isBridge, cfg.bridge)
    if not st.bridge then return nil, "no ME Bridge" end
    for _, it in ipairs(items) do
      if it.pat then return nil, "wildcard " .. it.src .. ": with from = \"me\" items need exact ids" end
    end
  else
    if not cfg.from or not peripheral.isPresent(cfg.from) then return nil, "from " .. tostring(cfg.from) .. " not found" end
    if not util.hasMethod(cfg.from, "pushItems") then
      return nil, cfg.from .. " is not an inventory computers can take from (no pushItems)"
    end
    st.from = cfg.from
    st.uses[2] = cfg.from
  end
  return st
end

local function countIn(list)
  local t = {}
  for _, it in pairs(list or {}) do t[it.name] = (t[it.name] or 0) + it.count end
  return t
end

-- How many of `id` to move now (nil = as many as fit), or 0 for none.
local function want(st, it, have)
  local n = it.keep and math.max(0, it.keep - (have or 0)) or nil
  if st.limit then n = n and math.min(n, st.limit) or st.limit end
  return n
end

local function feedFromChest(st, rep, ctx, have)
  local src = util.get(st.from, "list")
  if not src then ctx.flag(rep, "missing:" .. st.from); return 0 end
  local stock = countIn(src)
  -- ids to feed: exact ones, plus what the source holds that matches a wildcard
  local todo, seen = {}, {}
  for _, it in ipairs(st.items) do
    if it.id then
      if not seen[it.id] then seen[it.id] = true; todo[#todo + 1] = { id = it.id, keep = it.keep } end
    else
      for id in pairs(stock) do
        if not seen[id] and id:find(it.pat) then seen[id] = true; todo[#todo + 1] = { id = id, keep = it.keep } end
      end
    end
  end
  local total = 0
  for _, it in ipairs(todo) do
    local need = want(st, it, have[it.id])
    if need ~= 0 then
      local moved = 0
      for slot, s in pairs(src) do
        if s.name == it.id then
          local n = need and math.min(need - moved, s.count) or nil
          if n == 0 then break end
          local ok, m = util.call(st.from, "pushItems", st.to, slot, n, st.to_slot)
          if ok and type(m) == "number" then moved = moved + m end
          if not ok or m == 0 then break end -- `to` is full or refuses it
        end
      end
      if moved > 0 then ctx.add("use:item:" .. it.id, moved); total = total + moved
      elseif not stock[it.id] then
        if (have[it.id] or 0) == 0 then ctx.flag(rep, "feed_empty") end
      elseif it.keep then ctx.flag(rep, "feed_blocked") end
    end
  end
  return total
end

local function feedFromME(st, rep, ctx, have)
  if util.get(st.bridge, "isOnline") == false then ctx.flag(rep, "me_offline"); return 0 end
  local total = 0
  for _, it in ipairs(st.items) do
    local need = want(st, it, have[it.id])
    if need ~= 0 then
      local ok, moved = util.call(st.bridge, "exportItem", st.to,
        { name = it.id, count = need or 64, toSlot = st.to_slot })
      if ok and type(moved) == "number" and moved > 0 then
        ctx.add("use:item:" .. it.id, moved)
        total = total + moved
      else
        if not ok then ctx.debug("feeder", it.id, moved) end
        local s = util.get(st.bridge, "getItem", { name = it.id })
        local inME = type(s) == "table" and (s.count or s.amount) or 0
        if inME <= 0 then
          if (have[it.id] or 0) == 0 then ctx.flag(rep, "feed_empty") end
        elseif it.keep then ctx.flag(rep, "feed_blocked") end
      end
    end
  end
  return total
end

function D.read(st, rep, ctx)
  if ctx.isOn and not ctx.isOn() then ctx.gauge(rep, "fed", 0); return end
  local dst = util.get(st.to, "list")
  if not dst then ctx.flag(rep, "missing:" .. st.to); return end
  local have = countIn(dst)
  local fed = st.bridge and feedFromME(st, rep, ctx, have) or feedFromChest(st, rep, ctx, have)
  ctx.gauge(rep, "fed", fed)
  if fed > 0 then ctx.active(rep) end
end

return D
