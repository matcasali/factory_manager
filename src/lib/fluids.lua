-- Move fluid between two blocks on the wired network with CC alone (no ME Bridge).
-- The first route that works is used and remembered:
--   push  the source has pushFluid (CC generic tanks and machines)
--   pull  the destination has pullFluid
-- Mekanism tanks can't take part: CC reaches them without a side and Mekanism answers
-- that with a read-only view, and their own peripheral can only read (checked in the
-- CC and Mekanism jars). F.check explains that instead of moving nothing.
local util = require("lib.util")

local F = {}

local ROUTES = {
  { name = "push",
    can = function(s) return util.hasMethod(s.from, "pushFluid") end,
    run = function(s, fluid, limit) return util.call(s.from, "pushFluid", s.to, limit, fluid) end },
  { name = "pull",
    can = function(s) return util.hasMethod(s.to, "pullFluid") end,
    run = function(s, fluid, limit) return util.call(s.to, "pullFluid", s.from, limit, fluid) end },
}

function F.new(from, to) return { from = from, to = to } end

-- nil if fluid can be moved between the two, else the reason it can't.
function F.check(from, to)
  for _, n in ipairs({ from, to }) do
    if util.isModTank(n) then
      return n .. " is a Mekanism tank: computers can read it but can't move fluid in or out of it."
        .. " Use a non-Mekanism tank there (e.g. a Create fluid tank)"
    end
  end
  if not F.route(F.new(from, to)) then
    return ("neither %s nor %s can move fluid (no pushFluid / pullFluid)"):format(from, to)
  end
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
