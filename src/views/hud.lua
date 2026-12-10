-- Smart Glasses HUD: empty while everything is healthy, one line per problem otherwise.
--
-- UNTESTED API SHAPE. Advanced Peripherals 0.8 smart glasses: this assumes the
-- computer sees a peripheral (the Smart Glasses Interface / connected glasses) with
-- createText, clear and update. createText is tried with a properties table first
-- ({ text, x, y, color, shadow }) and then positionally (text, x, y, color).
-- Quick test in game:
--   lua> g = peripheral.find("smartGlasses") or peripheral.find("smart_glasses")
--   lua> g.createText({ text = "hi", x = 10, y = 10, color = 0xFFFFFF }) ; g.update()
-- If neither form shows text, fix drawText() below; nothing else depends on it.
package.path = "/fm/code/?.lua;/fm/code/?/init.lua;" .. package.path
local util = require("lib.util")

local V = {}
local DEFAULTS = { x = 6, y = 6, line_h = 10, max_lines = 8 }

local function settings()
  local ok, s = pcall(dofile, "/fm/view_settings.lua")
  return util.merge(DEFAULTS, ok and type(s) == "table" and s.hud or {})
end

local function findGlasses()
  return util.findName(function(n) return util.hasMethod(n, "createText") and util.hasMethod(n, "clear") end)
end

local function drawText(name, x, y, s, rgb)
  local ok = util.call(name, "createText", { text = s, x = x, y = y, color = rgb, shadow = true })
  if not ok then ok = util.call(name, "createText", s, x, y, rgb) end
  return ok
end

local function problems(M)
  local out = {}
  if M.shed and M.shed.cutoff then out[#out + 1] = { 0xA371F7, "Load shedding: priority <= " .. M.shed.cutoff .. " off" } end
  local p = M.power
  if p and p.frac and p.frac < 0.2 then out[#out + 1] = { 0xFF5F56, ("Power %d%%"):format(math.floor(p.frac * 100)) } end
  for _, label in ipairs(util.sortedKeys(M.modules or {})) do
    local m = M.modules[label]
    if m.st == "offline" or (m.sev or 0) > 0 then
      local col = (m.st == "offline" or m.sev >= 2) and 0xFF5F56 or 0xE3B341
      out[#out + 1] = { col, label .. ": " .. (m.al and m.al[1] or m.st) }
    end
  end
  return out
end

function V.run(client)
  local cfg = settings()
  local lastKey
  while true do
    os.pullEvent("fm_model")
    local name = findGlasses()
    if name and client.model then
      local list = client.connected and problems(client.model) or { { 0xFF5F56, "Factory hub not responding" } }
      local parts = {}
      for i, l in ipairs(list) do parts[i] = l[2] end
      local key = table.concat(parts, "\n")
      if key ~= lastKey then
        lastKey = key
        util.call(name, "clear")
        for i = 1, math.min(#list, cfg.max_lines) do
          drawText(name, cfg.x, cfg.y + (i - 1) * cfg.line_h, list[i][2], list[i][1])
        end
        if #list > cfg.max_lines then
          drawText(name, cfg.x, cfg.y + cfg.max_lines * cfg.line_h, ("+%d more"):format(#list - cfg.max_lines), 0xAAAAAA)
        end
        util.call(name, "update")
      end
    end
  end
end

if (...) ~= "views.hud" then require("lib.client").runView(V, "hud") end
return V
