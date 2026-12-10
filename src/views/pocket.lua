-- Pocket remote (26x20 advanced pocket computer with an ender modem upgrade).
-- List -> tap a module for its detail page -> ON / OFF. Scroll with the wheel or arrows.
-- Tap "!" in the header to show only modules with problems.
package.path = "/fm/code/?.lua;/fm/code/?/init.lua;" .. package.path
local util = require("lib.util")
local UI = require("lib.ui")
local C = UI.C

local V = {}
local S = { scroll = 0, detail = nil, onlyProblems = false, toast = nil, rows = 0 }

local function problem(m)
  return (m.sev or 0) > 0 or m.st == "offline" or m.st == "fault" or m.st == "stale"
end

local function listRows(M)
  local groups = {}
  for label, m in pairs(M.modules or {}) do
    if not S.onlyProblems or problem(m) then
      groups[m.g or ""] = groups[m.g or ""] or {}
      table.insert(groups[m.g or ""], label)
    end
  end
  local rows = {}
  for _, g in ipairs(util.sortedKeys(groups)) do
    rows[#rows + 1] = { group = g }
    table.sort(groups[g])
    for _, l in ipairs(groups[g]) do rows[#rows + 1] = { label = l } end
  end
  return rows
end

local function drawList(cv, client, w, h)
  local M = client.model or { modules = {} }
  cv:fill(1, 1, w, 1, C.head)
  cv:write(1, 1, client.connected and ("%d/%d online"):format(M.online or 0, M.total or 0) or "no hub", client.connected and C.text or C.fault, C.head)
  cv:button(w - 2, 1, "!", S.onlyProblems and C.bg or C.warn, S.onlyProblems and C.warn or C.head,
    function() S.onlyProblems = not S.onlyProblems; S.scroll = 0 end)
  local p = M.power
  if p and p.frac then cv:writeR(w - 4, 1, math.floor(p.frac * 100) .. "%", p.frac < 0.2 and C.fault or C.dim, C.head) end

  local rows = listRows(M)
  S.rows = #rows
  local view = h - 2
  S.scroll = math.max(0, math.min(S.scroll, #rows - view))
  for i = 1, view do
    local r = rows[i + S.scroll]
    if not r then break end
    local y = i + 1
    if r.group then
      cv:write(1, y, util.trunc(r.group == "" and "(ungrouped)" or r.group:upper(), w), C.accent)
    else
      local m = M.modules[r.label]
      local glyph, gcol, tcol = UI.style(m)
      cv:write(1, y, glyph, gcol)
      local right = m.st == "running" and (m.prim and m.r and m.r[m.prim] and util.fmtRate(m.prim, m.r[m.prim]) or "") or m.st:sub(1, 4):upper()
      cv:write(3, y, util.trunc(m.n, w - 3 - #right - 1), (m.sev or 0) > 0 and C.text or tcol)
      cv:writeR(w, y, right, (m.sev or 0) > 0 and gcol or C.dim)
      cv:area(1, y, w, 1, function() S.detail = r.label end)
    end
  end
  local foot = S.toast and S.toast or ("tap a module  " .. string.char(24) .. string.char(25) .. " scroll")
  cv:write(1, h, util.trunc(foot, w), C.dim)
end

local function drawDetail(cv, client, w, h)
  local M = client.model or { modules = {} }
  local label = S.detail
  local m = M.modules and M.modules[label]
  cv:fill(1, 1, w, 1, C.head)
  cv:button(1, 1, "<", C.bg, C.accent, function() S.detail = nil end)
  cv:write(4, 1, util.trunc(label, w - 4), C.text, C.head)
  if not m then cv:write(1, 3, "module gone", C.dim); return end
  local glyph, gcol = UI.style(m)
  cv:write(1, 2, glyph .. " " .. m.st:upper(), gcol)
  cv:writeR(w, 2, "prio " .. tostring(m.pr), C.dim)
  cv:write(1, 3, ("want %s  is %s"):format(m.d and "ON" or "OFF", m.a == nil and "?" or (m.a and "ON" or "OFF")),
    (m.a ~= nil and m.a ~= m.d) and C.fault or C.dim)
  if m.why and m.why ~= "on" then cv:writeR(w, 3, util.trunc(m.why, 12), C.held) end
  local x = 1
  x = x + cv:button(x, 5, "ON", C.bg, C.ok, function() S.cmd = "modules " .. label .. " on" end) + 1
  x = x + cv:button(x, 5, "OFF", C.bg, C.off, function() S.cmd = "modules " .. label .. " off" end) + 1
  cv:button(x, 5, "REBOOT", C.bg, C.dim, function() S.cmd = "modules " .. label .. " reboot" end)
  local y = 7
  cv:spark(1, y, w, 2, client.hist[label] or {}, C.ok, C.tile)
  y = y + 3
  for _, k in ipairs(util.sortedKeys(m.r or {}, function(a, b) return m.r[a] > m.r[b] end)) do
    if y > h - 4 then break end
    cv:write(1, y, util.trunc(util.shortKey(k), w - 8), C.dim)
    cv:writeR(w, y, util.fmtRate(k, m.r[k]), C.text)
    y = y + 1
  end
  local g = m.ga or {}
  if g.energy_max and g.energy_max > 0 and y <= h - 3 then
    cv:write(1, y, "FE", C.dim)
    cv:bar(4, y, w - 9, g.energy / g.energy_max, C.ok, C.tile)
    cv:writeR(w, y, math.floor(g.energy / g.energy_max * 100) .. "%", C.text)
    y = y + 1
  end
  y = y + 1
  for _, t in ipairs(m.al or {}) do
    if y > h then break end
    cv:write(1, y, util.trunc(t, w), (m.sev or 0) >= 2 and C.fault or C.warn)
    y = y + 1
  end
  if S.toast then cv:write(1, h, util.trunc(S.toast, w), C.accent) end
end

function V.run(client)
  local t = term.current()
  UI.applyPalette(t)
  local w, h = t.getSize()
  local cv = UI.canvas(w, h, C.bg)
  while true do
    cv:clear()
    if S.detail then drawDetail(cv, client, w, h) else drawList(cv, client, w, h) end
    cv:present(t)
    local ev, a, b, c = os.pullEvent()
    if ev == "mouse_click" then
      local action = cv:hit(b, c)
      if action then action() end
    elseif ev == "mouse_scroll" and not S.detail then
      S.scroll = S.scroll + a
    elseif ev == "key" then
      if a == keys.up then S.scroll = S.scroll - 1
      elseif a == keys.down then S.scroll = S.scroll + 1
      elseif a == keys.backspace then S.detail = nil end
    end
    if S.cmd then
      local line = S.cmd
      S.cmd = nil
      S.toast = "..."
      local res = client.command(line, "pocket")
      S.toast = res and res[1] or "done"
    end
  end
end

if (...) ~= "views.pocket" then require("lib.client").runView(V, "pocket") end
return V
