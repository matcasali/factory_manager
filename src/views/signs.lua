-- Create Display Link signs: 2-3 headline numbers on display boards / nixie tubes.
--
-- Settings (/fm/view_settings.lua -> signs = { ... }):
--   links = { ["<display link peripheral name>"] = { "power", "online", "item:minecraft:iron_ingot" } }
--   default = { "power", "online", "alerts" }   for links not listed
-- Line kinds: power, online, alerts, top, item:<id> (made in the last hour),
--             stock:<id> (ME amount of a rule item), text:<literal>
--
-- Display Link methods used: getSize, clear, setCursorPos, write, update.
package.path = "/fm/code/?.lua;/fm/code/?/init.lua;" .. package.path
local util = require("lib.util")

local V = {}
local DEFAULTS = { links = {}, default = { "power", "online", "alerts" } }

local function settings()
  local ok, s = pcall(dofile, "/fm/view_settings.lua")
  return util.merge(DEFAULTS, ok and type(s) == "table" and s.signs or {})
end

local function isLink(n)
  return util.hasMethod(n, "update") and util.hasMethod(n, "write") and util.hasMethod(n, "getSize")
    and not peripheral.hasType(n, "monitor")
end

local function lineFor(kind, M)
  if kind == "power" then
    local p = M.power or {}
    if not p.frac then return "Power --" end
    local r = p.rate or 0
    return ("Power %d%% %s"):format(math.floor(p.frac * 100), r > 1 and ("+" .. util.fmt(r)) or r < -1 and util.fmt(r) or "")
  elseif kind == "online" then
    return ("Online %d/%d"):format(M.online or 0, M.total or 0)
  elseif kind == "alerts" then
    local n = 0
    for _, m in pairs(M.modules or {}) do if (m.sev or 0) > 0 or m.st == "offline" then n = n + 1 end end
    return n == 0 and "All OK" or ("Alerts " .. n)
  elseif kind == "top" then
    local top = M.top or {}
    local k = util.sortedKeys(top, function(a, b) return top[a] > top[b] end)[1]
    return k and (util.shortKey(k) .. " " .. util.fmt(top[k]) .. "/h") or "-"
  elseif kind:find("^item:") or kind:find("^fluid:") then
    local t = 0
    for _, m in pairs(M.modules or {}) do t = t + ((m.h or {})[kind] or 0) end
    return util.shortKey(kind) .. " " .. util.fmt(t) .. "/h"
  elseif kind:find("^stock:") then
    local key = kind:sub(7)
    if not key:find("^%w+:.+:") then key = "item:" .. key end
    local r = (M.rules or {})[key]
    return util.shortKey(key) .. " " .. (r and util.fmt(r.amt) or "?")
  elseif kind:find("^text:") then
    return kind:sub(6)
  end
  return kind
end

function V.run(client)
  local cfg = settings()
  local last = {}
  while true do
    local ev = os.pullEvent()
    if ev == "fm_model" and client.model then
      for _, name in ipairs(util.findAll(isLink)) do
        local kinds = cfg.links[name] or cfg.default
        local rows, cols = util.get(name, "getSize")
        rows, cols = rows or #kinds, cols or 16
        local lines = {}
        for i = 1, math.min(rows, #kinds) do lines[i] = util.trunc(lineFor(kinds[i], client.model), cols) end
        local key = table.concat(lines, "\n")
        if last[name] ~= key then
          last[name] = key
          util.call(name, "clear")
          for i, l in ipairs(lines) do
            util.call(name, "setCursorPos", 1, i)
            util.call(name, "write", l)
          end
          util.call(name, "update")
        end
      end
    end
  end
end

if (...) ~= "views.signs" then require("lib.client").runView(V, "signs") end
return V
