-- Main monitor wall. The text scale is picked from the wall size (largest scale that
-- still gives min_cols x min_rows), so an 8x6 wall runs at scale 1 (82x40).
-- Overview: header (online, power + trend + ETA, alerts, top outputs), then the group
-- tree: each group's header shows its totals, its factories' tiles and its subgroups
-- indented below. POWER / STOCK / EVENTS are a side panel on wide screens and big
-- tabs otherwise. Long text wraps; lists that don't fit get PREV / NEXT.
-- Tap a tile for its detail page, a group header for the group page, [-]/[+] to fold
-- a group, and the ON/OFF chip to switch it.
-- Run standalone (`views/dashboard`) or embedded in the hub (settings.embed.dashboard).
package.path = "/fm/code/?.lua;/fm/code/?/init.lua;" .. package.path
local util = require("lib.util")
local UI = require("lib.ui")
local C = UI.C

local V = {}

local DEFAULTS = {
  monitor = "auto", scale = "auto", min_cols = 60, min_rows = 24,
  tile_w = 24, side_w = 44, side_min_w = 120,
  side_rotate = 15, page_rotate = 20, detail_timeout = 90,
}

local function settings()
  local ok, s = pcall(dofile, "/fm/view_settings.lua")
  return util.merge(DEFAULTS, ok and type(s) == "table" and s.dashboard or {})
end

local PAGES = { "POWER", "STOCK", "EVENTS" }
local TABS = { "FACTORIES", "POWER", "STOCK", "EVENTS" }

---------------------------------------------------------------- helpers

local function why(m)
  if m.why == "master" then return "MASTER" end
  if m.why == "rule" then return "STOCK OK" end
  if m.why == "shed" then return "SHED" end
  if m.why and m.why:find("^group:") then return "GROUP OFF" end
  return "OFF"
end

local function rightTag(m)
  if m.st == "off" then return why(m) end
  if m.st == "running" then return "" end
  return m.st:upper()
end

local function groupOn(M, path)
  if M.switches.master == false then return false end
  if path == "" then return true end
  for _, a in ipairs(util.ancestors(path .. "/x")) do
    if M.switches[a] == false then return false end
  end
  return true
end

local function sparkColour(m)
  if m.st == "offline" or m.st == "fault" or (m.sev or 0) >= 2 then return C.fault end
  if (m.sev or 0) == 1 or m.st == "stale" then return C.warn end
  if m.st == "off" then return (m.why == "rule" or m.why == "shed") and C.held or C.off end
  return C.ok
end

local function contextLine(m)
  if m.al and #m.al > 0 then return m.al[1], (m.sev or 0) >= 2 and C.fault or C.warn end
  if m.st == "offline" then return "last seen " .. util.fmtDur(m.ago) .. " ago", C.fault end
  local parts = {}
  if m.prim and m.r and m.r[m.prim] then parts[#parts + 1] = util.shortKey(m.prim) .. " " .. util.fmtRate(m.prim, m.r[m.prim]) end
  local g = m.ga or {}
  if g.energy_max and g.energy_max > 0 then parts[#parts + 1] = math.floor(g.energy / g.energy_max * 100) .. "% FE" end
  if #parts == 0 then return m.st == "off" and "" or "no output yet", C.dim end
  return table.concat(parts, "  "), C.dim
end

-- Group path for people: "mob/dreadful" -> "MOB / DREADFUL"
local function pathTitle(path) return (path:upper():gsub("/", " / ")) end
local function lastPart(path) return path:match("[^/]+$") or path end

-- The group tree from the hub (M.groups), or a flat one built from labels if missing.
local function groupsOf(M)
  if M.groups then return M.groups end
  local G = {}
  for label, m in pairs(M.modules or {}) do
    local g = m.g or ""
    if g ~= "" then
      G[g] = G[g] or { n = 0, run = 0, bad = 0, warn = 0, mods = {}, kids = {}, r = {}, h = {}, own = {}, ga = {} }
      table.insert(G[g].mods, label)
      G[g].n = G[g].n + 1
      if m.st == "running" then G[g].run = G[g].run + 1 end
    end
  end
  for _, g in pairs(G) do table.sort(g.mods) end
  return G
end

local function isOwn(g, k)
  for _, o in ipairs(g.own or {}) do if o == k then return true end end
  return false
end

-- Short figures for a group header / row: what is measured for the group first, then
-- the main output, then power. Returns a list of { text, colour }.
local function groupFigures(g)
  local out, seen = {}, {}
  for _, k in ipairs(g.own or {}) do
    if not k:find("^fe:") and g.r and g.r[k] then
      out[#out + 1] = { util.shortKey(k) .. " " .. util.fmtRate(k, g.r[k]), C.info }
      seen[k] = true
    end
  end
  local p = g.prim
  if p and not seen[p] and not p:find("^fe:") then
    out[#out + 1] = { util.shortKey(p) .. " " .. util.fmtRate(p, (g.r or {})[p] or 0), C.text }
  end
  if g.fe and g.fe > 0 then
    out[#out + 1] = { util.fmtRate("fe:out", g.fe), isOwn(g, "fe:out") and C.info or C.dim }
  end
  return out
end

---------------------------------------------------------------- state

local S = {
  page = 1, side = 1, tab = "FACTORIES", detail = nil, detailAt = 0, lastTouch = 0, toast = nil,
  gdetail = nil, gstack = {}, collapsed = {},
  pages = {}, scroll = {}, client = nil, cfg = nil, mon = nil, monName = nil, cv = nil, busy = false,
}

local function openGroup(path, push)
  if push and S.gdetail then S.gstack[#S.gstack + 1] = S.gdetail
  elseif not push then S.gstack = {} end
  S.gdetail, S.detail, S.detailAt = path, nil, util.now()
  S.scroll.gl, S.scroll.gr = 1, 1
end

local function openModule(label)
  S.detail, S.detailAt = label, util.now()
  S.scroll.dl, S.scroll.dr = 1, 1
end

local function command(line)
  if S.busy then return end
  S.busy = true
  S.toast = { text = "> " .. line, t = util.now() }
  os.queueEvent("fm_redraw")
  local res = S.client.command(line, "dashboard")
  S.toast = { text = (res and res[1]) or "done", t = util.now() }
  S.busy = false
  os.queueEvent("fm_redraw")
end

---------------------------------------------------------------- documents
-- A document is a list of rows; each row a list of ops drawn relative to its box:
--   { "t", x, text, fg }   text at column x
--   { "r", x2, text, fg }  right-aligned, ending at column x2 (negative = from the right edge)
--   { "bar", x, w, frac, fg }
--   { "tap", fn }          the whole row is a touch target

local Doc = {}
Doc.__index = Doc

local function doc(w) return setmetatable({ w = w, rows = {} }, Doc) end

function Doc:row(ops) self.rows[#self.rows + 1] = ops or {}; return self.rows[#self.rows] end
function Doc:blank() self:row() end
function Doc:title(s) self:row({ { "t", 1, s, C.accent } }) end

-- Wrapped paragraph, optionally indented.
function Doc:text(s, fg, indent)
  indent = indent or 0
  for _, l in ipairs(util.wrap(s, self.w - indent)) do self:row({ { "t", 1 + indent, l, fg or C.text } }) end
end

-- Label column plus a wrapped value.
function Doc:kv(label, value, fg, lw)
  lw = lw or 10
  for i, l in ipairs(util.wrap(value, self.w - lw)) do
    local r = self:row({ { "t", lw + 1, l, fg or C.text } })
    if i == 1 then table.insert(r, 1, { "t", 1, label, C.dim }) end
  end
end

-- Draws rows that fit; when they don't, the last row becomes a PREV / NEXT pager
-- (each half of the row is a touch target). `key` keeps the page per list.
local function drawDoc(cv, x0, y0, w, h, d, key)
  if h <= 0 then return end
  local n, per = #d.rows, h
  if n > h then per = math.max(1, h - 1) end
  local pages = math.max(1, math.ceil(n / per))
  local pg = math.min(S.scroll[key] or 1, pages)
  S.scroll[key] = pg
  local first = (pg - 1) * per
  for i = 1, math.min(per, n - first) do
    local y = y0 + i - 1
    for _, op in ipairs(d.rows[first + i]) do
      if op[1] == "t" then
        cv:write(x0 + op[2] - 1, y, util.trunc(op[3], w - op[2] + 1), op[4])
      elseif op[1] == "r" then
        local x2 = op[2] < 0 and (w + op[2] + 1) or op[2]
        cv:writeR(x0 + x2 - 1, y, op[3], op[4])
      elseif op[1] == "bar" then
        cv:bar(x0 + op[2] - 1, y, op[3], op[4], op[5], C.tile)
      elseif op[1] == "tap" then
        cv:area(x0, y, w, 1, op[2])
      end
    end
  end
  if pages > 1 then
    local y = y0 + h - 1
    local half = math.floor(w / 2)
    cv:fill(x0, y, w, 1, C.head)
    cv:write(x0 + 1, y, "< PREV", pg > 1 and C.accent or C.dim, C.head)
    cv:writeR(x0 + w - 2, y, "NEXT >", pg < pages and C.accent or C.dim, C.head)
    local mid = ("%d/%d"):format(pg, pages)
    cv:write(x0 + math.floor((w - #mid) / 2), y, mid, C.dim, C.head)
    cv:area(x0, y, half, 1, function() S.scroll[key] = math.max(1, pg - 1) end)
    cv:area(x0 + half, y, w - half, 1, function() S.scroll[key] = math.min(pages, pg + 1) end)
  end
end

---------------------------------------------------------------- header

local function drawHeader(cv, M, w)
  cv:fill(1, 1, w, 3, C.head)
  local x = 2
  -- Writes s at x on row y if it fits before `limit`, then advances x.
  local function put(y, s, fg, limit)
    if x + #s - 1 > (limit or w - 1) then return false end
    cv:write(x, y, s, fg, C.head)
    x = x + #s + 2
    return true
  end

  local right = os.date("%H:%M")
  if #S.pages > 1 and not S.detail and not S.gdetail and S.tab == "FACTORIES" then right = ("page %d/%d  "):format(S.page, #S.pages) .. right end
  cv:writeR(w - 1, 1, right, C.dim, C.head)
  if #S.pages > 1 then cv:area(w - #right - 1, 1, #right + 1, 1, function() S.page = S.page % #S.pages + 1 end) end
  local limit1 = w - #right - 3
  put(1, "FACTORIES", C.text, limit1)
  if not S.client.connected then
    put(1, "HUB NOT RESPONDING", C.fault, limit1)
  else
    put(1, ("%d/%d online"):format(M.online or 0, M.total or 0), C.dim, limit1)
  end
  local faults, warns = 0, 0
  for _, m in pairs(M.modules or {}) do
    if (m.sev or 0) >= 2 or m.st == "fault" or m.st == "offline" then faults = faults + 1
    elseif (m.sev or 0) == 1 or m.st == "stale" then warns = warns + 1 end
  end
  if faults > 0 then put(1, faults .. " FAULT", C.fault, limit1) end
  if warns > 0 then put(1, warns .. " WARN", C.warn, limit1) end
  if faults == 0 and warns == 0 then put(1, "all healthy", C.dim, limit1) end
  if M.switches and M.switches.master == false then put(1, "MASTER OFF", C.fault, limit1) end

  x = 2
  local p = M.power or {}
  put(2, "POWER", C.dim)
  if p.max then
    local col = p.frac < 0.2 and C.fault or p.frac < 0.4 and C.warn or C.ok
    local bw = math.max(6, math.min(20, math.floor(w / 6)))
    cv:bar(x, 2, bw, p.frac, col, C.tile)
    x = x + bw + 1
    put(2, ("%d%%"):format(math.floor(p.frac * 100)), p.frac < 0.2 and C.fault or C.text)
    local r = p.rate or 0
    local arrow, acol = "=", C.dim
    if r > 1 then arrow, acol = string.char(30), C.okHi elseif r < -1 then arrow, acol = string.char(31), C.warn end
    put(2, arrow .. " " .. util.fmt(r) .. " FE/t", acol)
    if p.eta then
      put(2, (r < 0 and "empty in " or "full in ") .. util.fmtDur(p.eta), (r < 0 and p.eta < 3600) and C.fault or C.dim)
    end
  else
    put(2, "no data", C.dim)
  end
  if M.shed and M.shed.cutoff then put(2, "SHEDDING prio <= " .. M.shed.cutoff, C.held) end

  -- Row 3: a command result for a few seconds, else the top outputs of the last hour.
  x = 2
  if S.toast and util.now() - S.toast.t < 6000 then
    cv:write(2, 3, util.trunc(S.toast.text, w - 3), C.accent, C.head)
    return
  end
  put(3, "LAST HOUR", C.dim)
  local top = M.top or {}
  for _, k in ipairs(util.sortedKeys(top, function(a, b) return top[a] > top[b] end)) do
    if not put(3, util.shortKey(k) .. " " .. util.fmt(top[k]), C.text) then break end
  end
end

local function drawTabs(cv, y, w)
  local n = #TABS
  local tw = math.floor((w - 2 - (n - 1)) / n)
  local x = 2
  for i, name in ipairs(TABS) do
    local sel = S.tab == name
    local wd = (i == n) and (w - 1 - x + 1) or tw
    cv:button(x, y, name, sel and C.bg or C.text, sel and C.accent or C.head, function()
      S.tab = name
      S.scroll[name] = 1
    end, 3, wd)
    x = x + wd + 1
  end
end

---------------------------------------------------------------- overview

-- Pages of items: group headers (indented by depth) and tiles. Ungrouped factories
-- come first, then each top-level group with its factories and then its subgroups.
local function layout(M, areaW, areaH)
  local cfg = S.cfg
  local G = groupsOf(M)
  local pages, y = { {} }, 1
  local function newPage() pages[#pages + 1] = {}; y = 1 end
  local function put(item) table.insert(pages[#pages], item) end

  local function tiles(path, labels, indent)
    local w = areaW - indent
    local cols = math.max(1, math.floor((w + 1) / (cfg.tile_w + 1)))
    local tileW = math.floor((w + 1) / cols) - 1
    local col = 0
    for _, label in ipairs(labels) do
      if col == 0 and y + 3 > areaH then
        newPage()
        put({ kind = "group", path = path, y = y, indent = indent, cont = true })
        y = y + 1
      end
      put({ kind = "tile", label = label, x = indent + col * (tileW + 1) + 1, y = y, w = tileW })
      col = col + 1
      if col == cols then col = 0; y = y + 5 end
    end
    if col ~= 0 then y = y + 5 end
  end

  local function walk(path)
    local g = G[path]
    if not g then return end
    local depth = select(2, path:gsub("/", ""))
    local indent = math.min(depth, 4) * 2
    local folded = S.collapsed[path]
    local need = (folded or (#(g.mods or {}) == 0)) and 1 or 5
    if y + need - 1 > areaH and y > 1 then newPage() end
    put({ kind = "group", path = path, y = y, indent = indent })
    y = y + 1
    if folded then return end
    local labels = {}
    for _, l in ipairs(g.mods or {}) do if M.modules[l] then labels[#labels + 1] = l end end
    table.sort(labels, function(a, b2) return M.modules[a].n < M.modules[b2].n end)
    tiles(path, labels, indent)
    for _, kp in ipairs(g.kids or {}) do walk(kp) end
  end

  local loose = {}
  for label, m in pairs(M.modules or {}) do if (m.g or "") == "" then loose[#loose + 1] = label end end
  if #loose > 0 then
    table.sort(loose)
    put({ kind = "group", path = "", y = y, indent = 0, labels = loose })
    y = y + 1
    tiles("", loose, 0)
  end
  for _, path in ipairs(util.sortedKeys(G)) do
    if not path:find("/") then walk(path) end
  end
  return pages
end

local function drawGroupHeader(cv, x0, y, w, item, M)
  local path = item.path
  local x, wd = x0 + item.indent, w - item.indent
  cv:fill(x, y, wd, 1, C.head)
  if path == "" then
    local run = 0
    for _, l in ipairs(item.labels or {}) do if M.modules[l] and M.modules[l].st == "running" then run = run + 1 end end
    cv:write(x + 1, y, "(ungrouped)", C.accent, C.head)
    cv:write(x + 13, y, ("%d/%d running"):format(run, #(item.labels or {})), C.dim, C.head)
    return
  end
  local g = groupsOf(M)[path] or {}
  local on = groupOn(M, path)
  local folded = S.collapsed[path]

  -- fold toggle
  cv:write(x, y, folded and "[+]" or "[-]", C.dim, C.head)
  cv:area(x, y, 3, 1, function() S.collapsed[path] = not folded or nil end)

  -- ON/OFF chip on the right
  local chip = on and "  ON  " or "  OFF  "
  local chipX = x + wd - #chip
  cv:write(chipX, y, chip, C.bg, on and C.ok or C.held)

  -- the rest opens the group page
  local limit = chipX - 2
  local cx = x + 4
  local function put(s, fg)
    if cx + #s - 1 > limit then return false end
    cv:write(cx, y, s, fg, C.head)
    cx = cx + #s + 2
    return true
  end
  local name = (item.cont or item.indent == 0) and pathTitle(path) or lastPart(path):upper()
  if item.cont then name = name .. " (cont.)" end
  put(util.trunc(name, math.max(4, limit - cx + 1)), on and C.accent or C.held)
  put(("%d/%d run"):format(g.run or 0, g.n or 0), C.dim)
  if (g.bad or 0) > 0 then put(g.bad .. " FAULT", C.fault) end
  if (g.warn or 0) > 0 then put(g.warn .. " WARN", C.warn) end
  for _, f in ipairs(groupFigures(g)) do if not put(f[1], f[2]) then break end end
  cv:area(x + 3, y, chipX - x - 3, 1, function() openGroup(path, false) end)
  cv:area(chipX, y, #chip, 1, function()
    command(("modules %s %s"):format(path, on and "off" or "on"))
  end)
end

local function drawTile(cv, x, y, w, label, m, series)
  local glyph, gcol, tcol, tbg = UI.style(m)
  cv:fill(x, y, w, 4, tbg)
  cv:write(x + 1, y, glyph, gcol, tbg)
  local tag = rightTag(m)
  cv:write(x + 3, y, util.trunc(m.n, w - 4 - (#tag > 0 and #tag + 1 or 0)), tcol, tbg)
  if #tag > 0 then cv:writeR(x + w - 2, y, tag, gcol, tbg) end
  cv:spark(x + 1, y + 1, w - 2, 2, series or {}, sparkColour(m), tbg)
  local txt, col = contextLine(m)
  cv:write(x + 1, y + 3, util.trunc(txt, w - 2), col, tbg)
  cv:area(x, y, w, 4, function() openModule(label) end)
end

local function drawOverview(cv, M, x0, y0, areaW, areaH)
  S.pages = layout(M, areaW, areaH)
  if S.page > #S.pages then S.page = 1 end
  for _, item in ipairs(S.pages[S.page] or {}) do
    if item.kind == "group" then
      drawGroupHeader(cv, x0, y0 + item.y - 1, areaW, item, M)
    else
      drawTile(cv, x0 + item.x - 1, y0 + item.y - 1, item.w, item.label, M.modules[item.label], S.client.hist[item.label])
    end
  end
  if not next(M.modules or {}) then
    local d = doc(areaW)
    d:text("No modules yet. Label a factory computer and install the agent.", C.dim)
    drawDoc(cv, x0, y0 + 1, areaW, areaH - 1, d, "empty")
  end
end

---------------------------------------------------------------- power / stock / events

local function pageDoc(M, page, w)
  local d = doc(w)
  if page == "POWER" then
    local p = M.power or {}
    if p.max then
      local bw = math.max(4, w - 16)
      d:row({ { "t", 1, "Stored", C.dim }, { "bar", 11, bw, p.frac, p.frac < 0.2 and C.fault or C.ok },
        { "r", -1, math.floor(p.frac * 100) .. "%", C.text } })
      d:kv("", util.fmt(p.e) .. " / " .. util.fmt(p.max) .. " FE", C.dim)
      d:kv("Trend", util.fmt(p.rate or 0) .. " FE/t", (p.rate or 0) < -1 and C.warn or C.text)
      if p.eta then d:kv("", ((p.rate or 0) < 0 and "empty in " or "full in ") .. util.fmtDur(p.eta)) end
    else
      d:kv("Stored", "no power group online", C.dim)
    end
    d:kv("Shedding", M.shed and M.shed.cutoff and ("priority <= " .. M.shed.cutoff .. " paused") or "none",
      M.shed and M.shed.cutoff and C.held or C.dim)
    local me = M.me or {}
    if me.energy then d:kv("ME", util.fmt(me.energy) .. " / " .. util.fmt(me.energy_max or 0) .. " FE", C.dim) end
    if me.usage then d:kv("ME use", util.fmt(me.usage) .. " FE/t", C.text) end
    d:blank()
    d:title("Top consumers")
    local cons = {}
    for label, m in pairs(M.modules or {}) do
      local r = (m.ga or {}).fe_out_rate
      if r and r > 0 then cons[#cons + 1] = { label, r } end
    end
    if me.usage and me.usage > 0 then cons[#cons + 1] = { "ME system", me.usage } end
    table.sort(cons, function(a, b) return a[2] > b[2] end)
    if #cons == 0 then d:text("no factory reports FE use (add an energy detector)", C.dim) end
    for _, c in ipairs(cons) do
      local v = util.fmt(c[2]) .. " FE/t"
      d:row({ { "t", 1, util.trunc(c[1], w - #v - 2), C.text }, { "r", -1, v, C.dim } })
    end
    -- per group, as a tree; blue = measured for the whole group
    local G = groupsOf(M)
    local rows = {}
    local function walk(path, depth)
      local g = G[path]
      if not g then return end
      if g.fe and g.fe > 0 then rows[#rows + 1] = { path, depth, g } end
      for _, kp in ipairs(g.kids or {}) do walk(kp, depth + 1) end
    end
    for _, path in ipairs(util.sortedKeys(G)) do if not path:find("/") then walk(path, 0) end end
    if #rows > 0 then
      d:blank()
      d:title("By group")
      for _, r in ipairs(rows) do
        local v = util.fmtRate("fe:out", r[3].fe)
        local ind = 1 + math.min(r[2], 4) * 2
        d:row({ { "t", ind, util.trunc(lastPart(r[1]), w - #v - ind - 1), C.text },
          { "r", -1, v, isOwn(r[3], "fe:out") and C.info or C.dim },
          { "tap", function() openGroup(r[1], false) end } })
      end
    end

  elseif page == "STOCK" then
    local rules = M.rules or {}
    if not next(rules) then d:text("No stock rules. Add one with: rules add <item> <low> <high>", C.dim) end
    for _, k in ipairs(util.sortedKeys(rules)) do
      local r = rules[k]
      local tag = r.need == false and "HOLD" or "MAKE"
      d:row({ { "t", 1, util.trunc(util.shortKey(k), w - 6), C.text }, { "r", -1, tag, r.need == false and C.held or C.ok } })
      local frac = r.amt and r.high > 0 and r.amt / r.high or 0
      local txt = util.fmt(r.amt) .. " (" .. util.fmt(r.low) .. "-" .. util.fmt(r.high) .. ")"
      d:row({ { "bar", 1, math.max(4, w - #txt - 2), frac, (r.amt or 0) < r.low and C.warn or C.ok }, { "r", -1, txt, C.dim } })
      d:blank()
    end
    local me = M.me or {}
    if me.items_total and me.items_total > 0 then
      local f = (me.items_used or 0) / me.items_total
      d:row({ { "t", 1, "ME items", C.dim }, { "bar", 11, math.max(4, w - 16), f, C.info }, { "r", -1, math.floor(f * 100) .. "%", C.text } })
    end

  else -- EVENTS, newest first, wrapped
    local ev = M.events or {}
    if #ev == 0 then d:text("no events yet", C.dim) end
    for i = #ev, 1, -1 do
      local e = ev[i]
      local col = e.kind == "fault" and C.fault or e.kind == "warn" and C.warn or e.kind == "recover" and C.okHi or C.text
      local lines = util.wrap((e.label and (e.label .. ": ") or "") .. e.text, w - 6)
      for j, l in ipairs(lines) do
        local r = d:row({ { "t", 7, l, col } })
        if j == 1 then table.insert(r, 1, { "t", 1, os.date("%H:%M", e.t / 1000), C.dim }) end
      end
    end
  end
  return d
end

local function drawSide(cv, M, x0, y0, w, h)
  cv:fill(x0 - 1, y0, 1, h, C.head)
  local page = PAGES[S.side]
  cv:write(x0 + 1, y0, page, C.accent)
  local dots = ""
  for i = 1, #PAGES do dots = dots .. (i == S.side and "\7" or "\183") .. " " end
  cv:writeR(x0 + w - 1, y0, dots, C.dim)
  cv:area(x0, y0, w, 1, function() S.side = S.side % #PAGES + 1 end)
  drawDoc(cv, x0 + 1, y0 + 2, w - 1, h - 2, pageDoc(M, page, w - 1), "side")
end

---------------------------------------------------------------- detail page

-- Rate table: name | now (last report) | avg (~2 min) | last hour. The avg column is
-- dropped when the page is too narrow. colOf(k) -> colour of the name and now.
local function rateRows(d, w, title, x, colOf)
  local wide = w >= 44
  local nameW = math.max(8, w - (wide and 33 or 22))
  local nowX, avgX = nameW + 10, nameW + 21
  local head = { { "t", 1, title, C.dim }, { "r", nowX, "now", C.dim }, { "r", -1, "last hour", C.dim } }
  if wide then table.insert(head, 3, { "r", avgX, "avg", C.dim }) end
  d:row(head)
  local keys = {}
  for k in pairs(x.h or {}) do keys[k] = true end
  for k in pairs(x.r or {}) do keys[k] = true end
  if not next(keys) then d:text("nothing counted yet", C.dim) end
  for _, k in ipairs(util.sortedKeys(keys)) do
    local col = colOf(k)
    local now = (x.i or {})[k]
    local row = { { "t", 1, util.trunc(util.shortKey(k), nameW - 1), col },
      { "r", nowX, now and util.fmtRate(k, now) or "-", col },
      { "r", -1, util.fmt((x.h or {})[k] or 0), C.dim } }
    if wide then table.insert(row, 3, { "r", avgX, util.fmtRate(k, (x.r or {})[k]), C.dim }) end
    d:row(row)
  end
end

local function outputsDoc(m, w)
  local d = doc(w)
  rateRows(d, w, "OUTPUT / INPUT", m, function(k) return k:find("^use:") and C.orange or C.text end)
  return d
end

local function stateDoc(M, m, w, d)
  d = d or doc(w)
  d:title("GAUGES")
  local g = m.ga or {}
  local any = false
  if g.energy_max and g.energy_max > 0 then
    local frac = g.energy / g.energy_max
    local v = util.fmt(g.energy) .. " FE"
    d:row({ { "t", 1, "energy", C.dim }, { "bar", 11, math.max(4, w - 12 - #v), frac, frac < 0.1 and C.fault or C.ok }, { "r", -1, v, C.text } })
    any = true
  end
  for _, k in ipairs(util.sortedKeys(g)) do
    if k ~= "energy" and k ~= "energy_max" then
      d:row({ { "t", 1, util.trunc(k, w - 12), C.dim }, { "r", -1, util.fmt(g[k], 2), C.text } })
      any = true
    end
  end
  if not any then d:text("none", C.dim) end
  d:blank()
  d:title("ALERTS")
  if #(m.al or {}) == 0 then d:text("none", C.dim) end
  for _, t in ipairs(m.al or {}) do d:text(t, (m.sev or 0) >= 2 and C.fault or C.warn) end
  if #(m.fl or {}) > 0 then d:text("flags: " .. table.concat(m.fl, ", "), C.dim) end
  d:blank()
  d:title("RULES")
  if #(m.rules or {}) == 0 then d:text("none", C.dim) end
  for _, k in ipairs(m.rules or {}) do
    local r = (M.rules or {})[k]
    if r then
      d:text(("%s: keep %s-%s, now %s, %s"):format(util.shortKey(k), util.fmt(r.low), util.fmt(r.high),
        util.fmt(r.amt), r.need == false and "HOLD (enough)" or "MAKE"), C.text)
    end
  end
  return d
end

local function drawDetail(cv, M, w, h)
  local label = S.detail
  local m = M.modules and M.modules[label]
  cv:fill(1, 1, w, 3, C.head)
  cv:area(1, 1, w, 3, function() S.detail = nil end) -- the whole header is a back button
  local bx = 2 + cv:button(2, 1, "< BACK", C.bg, C.accent, function() S.detail = nil end, 3) + 2
  if not m then cv:write(bx, 2, label .. " (gone)", C.dim, C.head); return end
  local glyph, gcol = UI.style(m)
  local info = ("#%s  profile %s  prio %s"):format(tostring(m.id), tostring(m.profile), tostring(m.pr))
  cv:write(bx, 1, util.trunc(label, w - bx), C.text, C.head)
  local want = m.d == nil and "?" or (m.d and "ON" or "OFF")
  local is = m.a == nil and "?" or (m.a and "ON" or "OFF")
  local st = glyph .. " " .. m.st:upper()
  cv:write(bx, 2, st, gcol, C.head)
  cv:write(bx + #st + 3, 2, util.trunc(("want %s (%s)  actual %s"):format(want, tostring(m.why), is), w - bx - #st - 4),
    (m.a ~= nil and m.d ~= m.a) and C.fault or C.dim, C.head)
  local l3 = m.up and ("up " .. util.fmtDur(m.up) .. "  report " .. util.fmtDur(m.ago) .. " ago") or ""
  if #l3 + #info + 3 <= w - bx then cv:writeR(w - 1, 3, info, C.dim, C.head) end
  cv:write(bx, 3, util.trunc(l3, w - bx), C.dim, C.head)

  -- big buttons
  local y = 5
  local bw = math.max(10, math.min(16, math.floor((w - 6) / 3)))
  local x = 2
  x = x + cv:button(x, y, "TURN ON", C.bg, C.ok, function() command("modules " .. label .. " on") end, 3, bw) + 2
  x = x + cv:button(x, y, "TURN OFF", C.bg, C.off, function() command("modules " .. label .. " off") end, 3, bw) + 2
  cv:button(x, y, "REBOOT", C.bg, C.dim, function() command("modules " .. label .. " reboot") end, 3, bw)
  if S.toast and util.now() - S.toast.t < 6000 then
    local tx = x + bw + 2
    if tx < w - 4 then cv:write(tx, y + 1, util.trunc(S.toast.text, w - tx - 1), C.accent) end
  end

  -- graph
  y = 9
  local sparkH = h >= 36 and 4 or 2
  cv:write(2, y, "LAST HOUR  " .. (m.prim and util.shortKey(m.prim) or "-"), C.dim)
  cv:fill(2, y + 1, w - 2, sparkH, C.tile)
  cv:spark(2, y + 1, w - 2, sparkH, S.client.hist[label] or {}, sparkColour(m), C.tile)
  y = y + sparkH + 2

  -- lists: two columns on wide screens, one paged column otherwise
  local areaH = h - y + 1
  if w >= 100 then
    local colW = math.floor((w - 4) / 2)
    drawDoc(cv, 2, y, colW, areaH, outputsDoc(m, colW), "dl")
    drawDoc(cv, 4 + colW, y, colW, areaH, stateDoc(M, m, colW), "dr")
  else
    local d = outputsDoc(m, w - 2)
    d:blank()
    stateDoc(M, m, w - 2, d)
    drawDoc(cv, 2, y, w - 2, areaH, d, "dl")
  end
end

---------------------------------------------------------------- group page

local function totalsDoc(g, w)
  local d = doc(w)
  local anyOwn = false
  rateRows(d, w, "TOTALS", g, function(k)
    local own = isOwn(g, k)
    anyOwn = anyOwn or own
    return own and C.info or (k:find("^use:") and C.orange or C.text)
  end)
  if anyOwn then d:text("blue: measured for the whole group", C.dim) end
  if next(g.ga or {}) then
    d:blank()
    d:title("GAUGES")
    for _, k in ipairs(util.sortedKeys(g.ga)) do
      d:row({ { "t", 1, util.trunc(k, w - 12), C.dim }, { "r", -1, util.fmt(g.ga[k], 2), C.info } })
    end
  end
  return d
end

local function membersDoc(M, g, w, d)
  d = d or doc(w)
  local G = groupsOf(M)
  d:title("MEMBERS")
  for _, kp in ipairs(g.kids or {}) do
    local k = G[kp] or {}
    local col = (k.bad or 0) > 0 and C.fault or (k.warn or 0) > 0 and C.warn or C.accent
    local v = ("%d/%d run"):format(k.run or 0, k.n or 0)
    d:row({ { "t", 1, "\16", col }, { "t", 3, util.trunc(lastPart(kp):upper(), w - #v - 4), col },
      { "r", -1, v, C.dim }, { "tap", function() openGroup(kp, true) end } })
  end
  for _, label in ipairs(g.mods or {}) do
    local m = M.modules[label]
    if m then
      local glyph, gcol = UI.style(m)
      local v = m.st == "running" and (m.prim and m.r and m.r[m.prim] and util.fmtRate(m.prim, m.r[m.prim]) or "running")
        or rightTag(m)
      d:row({ { "t", 1, glyph, gcol }, { "t", 3, util.trunc(m.n, w - #v - 4), C.text }, { "r", -1, v, C.dim },
        { "tap", function() openModule(label) end } })
    end
  end
  if #(g.kids or {}) == 0 and #(g.mods or {}) == 0 then d:text("empty", C.dim) end
  return d
end

local function drawGroupDetail(cv, M, w, h)
  local path = S.gdetail
  local g = groupsOf(M)[path]
  local function back() S.gdetail = table.remove(S.gstack) end
  cv:fill(1, 1, w, 3, C.head)
  cv:area(1, 1, w, 3, back)
  local bx = 2 + cv:button(2, 1, "< BACK", C.bg, C.accent, back, 3) + 2
  cv:write(bx, 1, util.trunc(pathTitle(path), w - bx), C.text, C.head)
  if not g then cv:write(bx, 2, "(gone)", C.dim, C.head); return end
  local on = groupOn(M, path)
  local x = bx
  local function put(y, s, fg)
    if x + #s - 1 > w - 1 then return end
    cv:write(x, y, s, fg, C.head)
    x = x + #s + 2
  end
  put(2, on and "ON" or "OFF", on and C.okHi or C.held)
  put(2, ("%d/%d running"):format(g.run or 0, g.n or 0), C.dim)
  if (g.bad or 0) > 0 then put(2, g.bad .. " FAULT", C.fault) end
  if (g.warn or 0) > 0 then put(2, g.warn .. " WARN", C.warn) end
  if (g.off or 0) > 0 then put(2, g.off .. " off", C.off) end
  x = bx
  for _, f in ipairs(groupFigures(g)) do put(3, f[1], f[2]) end

  local y = 5
  local bw = math.max(10, math.min(16, math.floor((w - 6) / 3)))
  x = 2
  x = x + cv:button(x, y, "TURN ON", C.bg, C.ok, function() command("modules " .. path .. " on") end, 3, bw) + 2
  x = x + cv:button(x, y, "TURN OFF", C.bg, C.off, function() command("modules " .. path .. " off") end, 3, bw) + 2
  x = x + cv:button(x, y, "ALL ON", C.bg, C.dim, function() command("modules " .. path .. " on all") end, 3, bw) + 2
  if S.toast and util.now() - S.toast.t < 6000 and x < w - 4 then
    cv:write(x, y + 1, util.trunc(S.toast.text, w - x - 1), C.accent)
  end

  y = 9
  local sparkH = h >= 36 and 4 or 2
  cv:write(2, y, "LAST HOUR  " .. (g.prim and util.shortKey(g.prim) or "-"), C.dim)
  cv:fill(2, y + 1, w - 2, sparkH, C.tile)
  cv:spark(2, y + 1, w - 2, sparkH, (S.client.ghist or {})[path] or {}, C.ok, C.tile)
  y = y + sparkH + 2

  local areaH = h - y + 1
  if w >= 100 then
    local colW = math.floor((w - 4) / 2)
    drawDoc(cv, 2, y, colW, areaH, totalsDoc(g, colW), "gl")
    drawDoc(cv, 4 + colW, y, colW, areaH, membersDoc(M, g, colW), "gr")
  else
    local d = totalsDoc(g, w - 2)
    d:blank()
    membersDoc(M, g, w - 2, d)
    drawDoc(cv, 2, y, w - 2, areaH, d, "gl")
  end
end

---------------------------------------------------------------- main

local function redraw()
  local mon = S.mon
  if not mon then return end
  local w, h = mon.getSize()
  if not S.cv or S.cv.w ~= w or S.cv.h ~= h then S.cv = UI.canvas(w, h, C.bg) end
  local cv = S.cv
  cv:clear()
  local M = S.client.model or { modules = {}, switches = {} }
  M.switches = M.switches or {}
  if S.detail then
    drawDetail(cv, M, w, h)
  elseif S.gdetail then
    drawGroupDetail(cv, M, w, h)
  else
    local wide = w >= S.cfg.side_min_w
    drawHeader(cv, M, w)
    local y0 = 5
    if not wide then
      drawTabs(cv, 5, w)
      y0 = 9
    end
    if wide then
      local sideW = S.cfg.side_w
      local areaW = w - sideW - 4
      drawOverview(cv, M, 2, y0, areaW, h - y0)
      drawSide(cv, M, w - sideW + 1, y0, sideW, h - y0 + 1)
    elseif S.tab == "FACTORIES" then
      drawOverview(cv, M, 2, y0, w - 2, h - y0)
    else
      drawDoc(cv, 2, y0, w - 2, h - y0 + 1, pageDoc(M, S.tab, w - 2), S.tab)
    end
  end
  cv:present(mon)
end

local function attach()
  local want = S.cfg.monitor
  S.monName = util.findName(function(n) return peripheral.hasType(n, "monitor") end, want ~= "auto" and want or nil)
  S.mon = S.monName and peripheral.wrap(S.monName)
  if S.mon then
    UI.autoScale(S.mon, S.cfg.min_cols, S.cfg.min_rows, S.cfg.scale)
    UI.applyPalette(S.mon)
    S.mon.setBackgroundColour(C.bg)
    S.mon.clear()
    S.cv = nil
  end
end

function V.run(client)
  S.client = client
  S.cfg = settings()
  attach()
  local sideTimer = os.startTimer(S.cfg.side_rotate)
  local pageTimer = os.startTimer(S.cfg.page_rotate)
  redraw()
  while true do
    local ev, a, b, c = os.pullEvent()
    local dirty = false
    if ev == "fm_model" or ev == "fm_redraw" then
      dirty = true
    elseif ev == "monitor_touch" and a == S.monName then
      S.lastTouch, S.detailAt = util.now(), util.now()
      local action = S.cv and S.cv:hit(b, c)
      if action then action() end
      dirty = true
    elseif ev == "timer" and a == sideTimer then
      -- the side panel only rotates while nobody is reading a later page of it
      if (S.scroll.side or 1) == 1 then S.side = S.side % #PAGES + 1 end
      sideTimer = os.startTimer(S.cfg.side_rotate)
      local idle = util.now() - S.lastTouch > S.cfg.detail_timeout * 1000
      if (S.detail or S.gdetail) and util.now() - S.detailAt > S.cfg.detail_timeout * 1000 then
        S.detail, S.gdetail, S.gstack = nil, nil, {}
      end
      if idle then S.tab = "FACTORIES"; S.scroll = {} end
      dirty = true
    elseif ev == "timer" and a == pageTimer then
      if #S.pages > 1 and not S.detail and not S.gdetail and util.now() - S.lastTouch > 30000 then
        S.page = S.page % #S.pages + 1
        dirty = true
      end
      pageTimer = os.startTimer(S.cfg.page_rotate)
    elseif ev == "peripheral" or ev == "peripheral_detach" or ev == "monitor_resize" then
      attach()
      dirty = true
    end
    if dirty then
      local ok, err = pcall(redraw)
      if not ok then util.err("dashboard:", err); S.cv = nil end
    end
  end
end

if (...) ~= "views.dashboard" then require("lib.client").runView(V, "dashboard") end
return V
