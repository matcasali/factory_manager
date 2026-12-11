-- Move fluid between two blocks on the wired network, whatever they are. The first
-- route that works is used and remembered:
--   push  the source has pushFluid (CC fluid_storage: most tanks and machines)
--   pull  the destination has pullFluid (CC can pull out of e.g. a Mekanism tank,
--         whose own peripheral has no pushFluid)
--   me    neither can: the ME Bridge imports from the source and exports into the
--         destination. Anything the destination refuses stays in ME.
-- Checked in the jars: CC's push/pull accept any peripheral whose target is a block
-- (Mekanism's are); AP 0.8.1a importFluid/exportFluid take (target, filter) and
-- return mB moved.
local util = require("lib.util")

local F = {}

function F.isBridge(n)
  return util.typeMatches(n, "me_?bridge") or (util.hasMethod(n, "importFluid") and util.hasMethod(n, "exportFluid"))
end

local ROUTES = {
  { name = "push",
    can = function(s) return util.hasMethod(s.from, "pushFluid") end,
    run = function(s, fluid, limit) return util.call(s.from, "pushFluid", s.to, limit, fluid) end },
  { name = "pull",
    can = function(s) return util.hasMethod(s.to, "pullFluid") end,
    run = function(s, fluid, limit) return util.call(s.to, "pullFluid", s.from, limit, fluid) end },
  { name = "me",
    can = function(s)
      if not s.bridge or not peripheral.isPresent(s.bridge) then s.bridge = util.findName(F.isBridge, s.bridgeName) end
      return s.bridge ~= nil
    end,
    run = function(s, fluid, limit)
      local ok, n = util.call(s.bridge, "importFluid", s.from, { name = fluid, amount = limit })
      if not ok then return false, n end
      if type(n) ~= "number" or n <= 0 then return true, 0 end
      local ok2, out = util.call(s.bridge, "exportFluid", s.to, { name = fluid, amount = n })
      if not ok2 then return false, out end
      return true, type(out) == "number" and out or 0
    end },
}

-- A mover for from -> to. bridgeName: "auto"/nil or an ME Bridge name for the me route.
function F.new(from, to, bridgeName)
  return { from = from, to = to, bridgeName = bridgeName ~= "auto" and bridgeName or nil }
end

-- Name of the first route available now, or nil.
function F.route(s)
  for _, r in ipairs(ROUTES) do if r.can(s) then return r.name end end
end

-- Move up to `limit` mB (nil = all that fits) of `fluid`. Returns mB moved, or nil, err.
function F.move(s, fluid, limit)
  local order = {}
  for _, r in ipairs(ROUTES) do if r.name == s.last then order[1] = r end end
  for _, r in ipairs(ROUTES) do if r.name ~= s.last then order[#order + 1] = r end end
  local lastErr
  for _, r in ipairs(order) do
    if r.can(s) then
      local ok, n = r.run(s, fluid, limit)
      if ok then
        s.last = r.name
        return type(n) == "number" and n or 0
      end
      lastErr = n
    end
  end
  s.last = nil
  return nil, lastErr or "no way to move fluid from " .. s.from .. " to " .. s.to
end

return F
