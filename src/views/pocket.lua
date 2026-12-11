-- Pocket remote (26x20 advanced pocket computer with an ender modem upgrade).
-- List (groups nested, indented) -> tap a module or group for its page -> ON / OFF.
-- Tap +/- in front of a group to fold it. Scroll with the wheel or arrows.
-- Tap "!" in the header to show only modules with problems.
package.path = "/fm/code/?.lua;/fm/code/?/init.lua;" .. package.path
local util = require("lib.util")
local UI = require("lib.ui")
local C = UI.C

local V = {}
local S = { scroll = 0, detail = nil, gdetail = nil, gstack = {}, collapsed = {}, onlyProblems = false, toast = nil, rows = 0 }


-- One rate line: name, then the last-report rate ("now") at the right edge, with the
-- ~2 min average in grey before it when there is room. x has r (avg) and i (now).
local function rateLine(cv, w, y, k, x, nameCol, valCol)
  local now = (x.i or {})[k]
  local nowTxt = util.fmtRate(k, now or (x.r or {})[k])
  local avgTxt = now and util.fmtRate(k, (x.r or {})[k]) or ""
  local name = util.shortKey(k)
  local room = w - #nowTxt - 1
  if avgTxt ~= "" and room - #avgTxt - 1 >= math.min(#name, 6) then
    cv:writeR(w - #nowTxt - 1, y, avgTxt, C.dim)
    room = room - #avgTxt - 1
  end
  cv:write(1, y, util.trunc(name, room - 1), nameCol)
  cv:writeR(w, y, nowTxt, valCol)
end
local function problem(m)
  return (m.sev or 0) > 0 or m.st == "offline" or m.st == "fault" or m.st == "stale"
end

local function groupsOf(M)
  if M.groups then return M.groups end
  local G = {}
  for label, m in pairs(M.modules or {}) do
    local g = m.g or ""
    if g ~= "" then
      G[g] = G[g] or { n = 0, run = 0, mods = {}, kids = {} }
      table.insert(G[g].mods, label)
      G[g].n = G[g].n + 1
      if m.st == "running" then G[g].run = G[g].run + 1 end
    end
  end
  return G
end

-- Rows: { group = path, depth = d } or { label = l, depth = d }. With the problem
-- filter on, groups without a problem below them are left out.
local function listRows(M)
  local G = groupsOf(M)
  local rows = {}
  local function keep(label) return not S.onlyProblems or problem(M.modules[label]) end
  local function walk(path, depth)
    local g = G[path]
    if not g then return end
    if S.onlyProblems and (g.bad or 0) + (g.warn or 0) == 0 then return end
    rows[#rows + 1] = { group = path, depth = depth }
    if S.collapsed[path] then return end
    local labels = {}
    for _, l in ipairs(g.mods or {}) do if M.modules[l] and keep(l) then labels[#labels + 1] = l end end
    table.sort(labels)
    for _, l in ipairs(labels) do rows[#rows + 1] = { label = l, depth = depth + 1 } end
    for _, kp in ipairs(g.kids or {}) do walk(kp, depth + 1) end
  end
  local loose = {}
  for label, m in pairs(M.modules or {}) do
    if (m.g or "") == "" and keep(label) then loose[#loose + 1] = label end
  end
  table.sort(loose)
  for _, l in ipairs(loose) do rows[#rows + 1] = { label = l, depth = 0 } end
  for _, path in ipairs(util.sortedKeys(G)) do if not path:find("/") then walk(path, 0) end end
  return rows
end

local function groupOn(M, path)
  local sw = M.switches or {}
  if sw.master == false then return false end
  for _, a in ipairs(util.ancestors(path .. "/x")) do if sw[a] == false then return false end end
  return true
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
    local ind = math.min(r.depth, 3)
    if r.group then
      local g = groupsOf(M)[r.group] or {}
      local col = (g.bad or 0) > 0 and C.fault or (g.warn or 0) > 0 and C.warn or (groupOn(M, r.group) and C.accent or C.held)
      cv:fill(1, y, w, 1, C.head)
      cv:write(1 + ind, y, S.collapsed[r.group] and "+" or "-", C.dim, C.head)
      local right = ("%d/%d"):format(g.run or 0, g.n or 0)
      cv:write(3 + ind, y, util.trunc((r.group:match("[^/]+$") or r.group):upper(), w - 3 - ind - #right - 1), col, C.head)
      cv:writeR(w, y, right, C.dim, C.head)
      cv:area(3 + ind, y, w - 2 - ind, 1, function() S.gdetail, S.gstack = r.group, {} end)
      cv:area(1, y, 2 + ind, 1, function() S.collapsed[r.group] = not S.collapsed[r.group] or nil end)
    else
      local m = M.modules[r.label]
      local glyph, gcol, tcol = UI.style(m)
      cv:write(1 + ind, y, glyph, gcol)
      local right = m.st == "running" and (m.prim and m.r and m.r[m.prim] and util.fmtRate(m.prim, m.r[m.prim]) or "") or m.st:sub(1, 4):upper()
      cv:write(3 + ind, y, util.trunc(m.n, w - 3 - ind - #right - 1), (m.sev or 0) > 0 and C.text or tcol)
      cv:writeR(w, y, right, (m.sev or 0) > 0 and gcol or C.dim)
      cv:area(1, y, w, 1, function() S.detail = r.label end)
    end
  end
  local foot = S.toast and S.toast or ("tap to open  " .. string.char(24) .. string.char(25) .. " scroll")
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
    rateLine(cv, w, y, k, m, C.dim, C.text)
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

local function drawGroup(cv, client, w, h)
  local M = client.model or { modules = {} }
  local path = S.gdetail
  local g = groupsOf(M)[path]
  cv:fill(1, 1, w, 1, C.head)
  cv:button(1, 1, "<", C.bg, C.accent, function() S.gdetail = table.remove(S.gstack) end)
  cv:write(4, 1, util.trunc(path:upper(), w - 4), C.text, C.head)
  if not g then cv:write(1, 3, "group gone", C.dim); return end
  local on = groupOn(M, path)
  cv:write(1, 2, on and "ON" or "OFF", on and C.okHi or C.held)
  cv:write(5, 2, ("%d/%d run"):format(g.run or 0, g.n or 0), C.dim)
  local bad = (g.bad or 0) > 0 and (g.bad .. " FAULT") or (g.warn or 0) > 0 and (g.warn .. " WARN") or ""
  cv:writeR(w, 2, bad, (g.bad or 0) > 0 and C.fault or C.warn)
  local x = 1
  x = x + cv:button(x, 4, "ON", C.bg, C.ok, function() S.cmd = "modules " .. path .. " on" end) + 1
  x = x + cv:button(x, 4, "OFF", C.bg, C.off, function() S.cmd = "modules " .. path .. " off" end) + 1
  cv:button(x, 4, "ALL ON", C.bg, C.dim, function() S.cmd = "modules " .. path .. " on all" end)
  cv:spark(1, 6, w, 2, (client.ghist or {})[path] or {}, C.ok, C.tile)
  local y = 9
  local own = {}
  for _, k in ipairs(g.own or {}) do own[k] = true end
  local r = g.r or {}
  for _, k in ipairs(util.sortedKeys(r, function(a, b) return r[a] > r[b] end)) do
    if y > h - 2 then break end
    rateLine(cv, w, y, k, g, own[k] and C.info or C.dim, own[k] and C.info or C.text)
    y = y + 1
  end
  y = y + 1
  local G = groupsOf(M)
  for _, kp in ipairs(g.kids or {}) do
    if y > h - 1 then break end
    local k = G[kp] or {}
    cv:write(1, y, "\16 " .. util.trunc((kp:match("[^/]+$") or kp):upper(), w - 8), C.accent)
    cv:writeR(w, y, ("%d/%d"):format(k.run or 0, k.n or 0), C.dim)
    cv:area(1, y, w, 1, function() S.gstack[#S.gstack + 1] = path; S.gdetail = kp end)
    y = y + 1
  end
  for _, label in ipairs(g.mods or {}) do
    if y > h - 1 then break end
    local m = M.modules[label]
    if m then
      local glyph, gcol = UI.style(m)
      cv:write(1, y, glyph, gcol)
      local right = m.st == "running" and (m.prim and m.r and m.r[m.prim] and util.fmtRate(m.prim, m.r[m.prim]) or "") or m.st:sub(1, 4):upper()
      cv:write(3, y, util.trunc(m.n, w - 3 - #right - 1), C.text)
      cv:writeR(w, y, right, C.dim)
      cv:area(1, y, w, 1, function() S.detail = label end)
      y = y + 1
    end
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
    if S.detail then drawDetail(cv, client, w, h)
    elseif S.gdetail then drawGroup(cv, client, w, h)
    else drawList(cv, client, w, h) end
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
      elseif a == keys.backspace then
        if S.detail then S.detail = nil else S.gdetail = table.remove(S.gstack) end
      end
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
