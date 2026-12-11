-- Sensor: keeps a factory's input stocked and counts what it put in as usage.
-- Whatever it moves is counted under use:item:<id> / use:fluid:<id>, which the hub shows
-- apart from production (and adds up per group like everything else).
--
-- Config:
--   to      = name            the factory's input: the machine itself or its input chest/tank.
--                             With items it must be an inventory CC can list (has list()).
--   from    = name | "me"     where it comes from: a chest/barrel/tank on the network, or
--                             "me" for the ME system through the ME Bridge
--   bridge  = "auto" | name   ME Bridge, only with from = "me"
--   items   = { ["minecraft:coal"] = 64, ["minecraft:iron_ore"] = 128 }
--               keep up to this many of each in `to`
--           | { "minecraft:coal", "minecraft:*_ore" }
--               as many as `to` takes
--             Wildcards (*) only with a chest source: ME needs exact ids.
--   fluids  = { ["minecraft:water"] = 8000 }   keep up to this many mB in `to`
--           | { "minecraft:water" }            as much as `to` takes
--             Exact ids only. Keep amounts need `to` to show its level: tanks(), or
--             getStored() on Mekanism tanks. Mekanism machines show neither, so list the
--             fluid without an amount for them.
--             From a tank, both ends must be non-Mekanism (CC moves the fluid, see
--             lib.fluids). From "me", the ME Bridge puts it in, Mekanism or not.
--   to_slot = nil | n         only put items into this slot of `to`
--   limit   = nil | n         most of each item (or mB of each fluid) to move per report
--
-- CC (pushItems, pushFluid/pullFluid, tanks) and AP 0.8.2a (exportItem(target, {name, count,
-- toSlot}) / exportFluid(target, {name, amount}) -> amount moved; getItem / getFluid({name})
-- -> table or nil) checked in their jars.
--
-- Nothing is fed while the factory is switched off.
--
-- Gauges: fed (items moved this report), fed_mb (mB of fluid moved this report).
-- Flags: feed_empty    an input `to` has none of, and the source has none either
--        feed_blocked  below its keep amount, the source has it, but nothing went in

local util = require("lib.util")
local fluids = require("lib.fluids")

local D = { kind = "sensor", name = "feeder" }

-- A target can take only so much per call (and an ME export of fluid may be split), so
-- one report keeps asking while each call still moves something.
local MAX_CALLS = 32

local function isBridge(n)
  return util.typeMatches(n, "me_?bridge")
    or (util.hasMethod(n, "exportItem") and util.hasMethod(n, "getItem") and util.hasMethod(n, "getCells"))
end

local function toPattern(s) return "^" .. s:gsub("[%^%$%(%)%%%.%[%]%+%-%?]", "%%%0"):gsub("%*", ".*") .. "$" end

-- items/fluids -> list of { id = exact or nil, pat = pattern or nil, keep = n or nil }
local function parseList(items)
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

local function given(v)
  if type(v) == "string" then v = { v } end
  if type(v) == "table" and next(v) ~= nil then return v end
end

function D.init(cfg, ctx)
  if not cfg.to or not peripheral.isPresent(cfg.to) then return nil, "to " .. tostring(cfg.to) .. " not found" end
  local items, fl = given(cfg.items), given(cfg.fluids)
  if not items and not fl then return nil, "feeder needs items or fluids" end
  items = items and parseList(items) or {}
  fl = fl and parseList(fl) or {}
  if #items > 0 and not util.hasMethod(cfg.to, "list") then
    return nil, cfg.to .. " is not an inventory computers can see into (no list())"
  end
  for _, f in ipairs(fl) do
    if f.pat then return nil, "fluid " .. f.src .. ": fluids need exact ids (no *)" end
    if f.keep and not util.isFluidHolder(cfg.to) then
      return nil, cfg.to .. " doesn't show its fluid level, so it can't keep " .. f.id .. " at an amount."
        .. " List it without one to fill it as much as it takes: fluids = { \"" .. f.id .. "\" }"
    end
  end
  local st = { to = cfg.to, items = items, fluids = fl, to_slot = cfg.to_slot, limit = cfg.limit, uses = { cfg.to } }
  if cfg.from == "me" then
    st.bridge = util.findName(isBridge, cfg.bridge)
    if not st.bridge then return nil, "no ME Bridge" end
    for _, it in ipairs(items) do
      if it.pat then return nil, "wildcard " .. it.src .. ": with from = \"me\" items need exact ids" end
    end
  else
    if not cfg.from or not peripheral.isPresent(cfg.from) then return nil, "from " .. tostring(cfg.from) .. " not found" end
    if #items > 0 and not util.hasMethod(cfg.from, "pushItems") then
      return nil, cfg.from .. " is not an inventory computers can take from (no pushItems)"
    end
    if #fl > 0 then
      local why = fluids.check(cfg.from, cfg.to)
      if why then return nil, why end
      st.mover = fluids.new(cfg.from, cfg.to)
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

-- mB of each fluid in a block (CC tanks() or a Mekanism tank's getStored()), or nil
-- if it can't be read.
local function tankLevels(name)
  local t = util.fluidsIn(name)
  if not t then return nil end
  local out = {}
  for _, f in ipairs(t) do out[f.name] = (out[f.name] or 0) + f.amount end
  return out
end

-- How many of `id` to move now (nil = as many as fit), or 0 for none.
local function want(st, it, have)
  local n = it.keep and math.max(0, it.keep - (have or 0)) or nil
  if st.limit then n = n and math.min(n, st.limit) or st.limit end
  return n
end

-- Call once(left) until `need` is moved (nil = no cap) or a call moves nothing.
local function repeatMove(once, need)
  local total = 0
  for _ = 1, MAX_CALLS do
    local left = need and need - total or nil
    if left and left <= 0 then break end
    local n = once(left)
    if not n or n <= 0 then break end
    total = total + n
  end
  return total
end

-- Nothing moved: say why if it matters. inSrc = amount in the source (nil = unknown).
local function nothingMoved(rep, ctx, it, have, inSrc)
  if inSrc == 0 then
    if (have or 0) == 0 then ctx.flag(rep, "feed_empty") end
  elseif inSrc and it.keep then
    ctx.flag(rep, "feed_blocked")
  end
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
      else nothingMoved(rep, ctx, it, have[it.id], stock[it.id] or 0) end
    end
  end
  return total
end

local function feedFromME(st, rep, ctx, have)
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
        nothingMoved(rep, ctx, it, have[it.id], type(s) == "table" and (s.count or s.amount) or 0)
      end
    end
  end
  return total
end

local function feedFluids(st, rep, ctx)
  local have = tankLevels(st.to) or {}
  local stock = st.mover and tankLevels(st.from) -- nil when the source can't be read
  local total = 0
  for _, f in ipairs(st.fluids) do
    local need = want(st, f, have[f.id])
    if need ~= 0 then
      local once
      if st.bridge then
        once = function(left)
          local ok, m = util.call(st.bridge, "exportFluid", st.to, { name = f.id, amount = left })
          if not ok then ctx.debug("feeder", f.id, m) end
          return ok and type(m) == "number" and m or 0
        end
      else
        once = function(left)
          local m, err = fluids.move(st.mover, f.id, left)
          if not m then ctx.debug("feeder", f.id, err) end
          return m or 0
        end
      end
      local moved = repeatMove(once, need)
      if moved > 0 then
        ctx.add("use:fluid:" .. f.id, moved)
        total = total + moved
      else
        local inSrc
        if st.bridge then
          local s = util.get(st.bridge, "getFluid", { name = f.id })
          inSrc = type(s) == "table" and (s.amount or s.count) or 0
        elseif stock then
          inSrc = stock[f.id] or 0
        end
        nothingMoved(rep, ctx, f, have[f.id], inSrc)
      end
    end
  end
  return total
end

function D.read(st, rep, ctx)
  local hasItems, hasFluids = #st.items > 0, #st.fluids > 0
  local function gauges(fed, mb)
    if hasItems then ctx.gauge(rep, "fed", fed) end
    if hasFluids then ctx.gauge(rep, "fed_mb", mb) end
  end
  if ctx.isOn and not ctx.isOn() then gauges(0, 0); return end
  if not peripheral.isPresent(st.to) then ctx.flag(rep, "missing:" .. st.to); return end
  if st.bridge and util.get(st.bridge, "isOnline") == false then ctx.flag(rep, "me_offline"); gauges(0, 0); return end
  local fed, mb = 0, 0
  if hasItems then
    local dst = util.get(st.to, "list")
    if not dst then ctx.flag(rep, "missing:" .. st.to); return end
    local have = countIn(dst)
    fed = st.bridge and feedFromME(st, rep, ctx, have) or feedFromChest(st, rep, ctx, have)
  end
  if hasFluids then mb = feedFluids(st, rep, ctx) end
  gauges(fed, mb)
  if fed > 0 or mb > 0 then ctx.active(rep) end
end

return D
