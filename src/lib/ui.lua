-- Drawing helpers shared by every screen: a 16-colour palette, an off-screen canvas
-- that only re-blits rows that changed, 2x3 teletext sparklines, and hit areas.
local util = require("lib.util")

local UI = {}

-- Semantic colour slots. The palette below repaints the 16 CC colours to match,
-- so code says C.fault instead of colours.red.
local C = {
  bg = colours.black, tile = colours.grey, dim = colours.lightGrey, text = colours.white,
  ok = colours.green, okHi = colours.lime, warn = colours.yellow, warnBg = colours.magenta,
  fault = colours.red, faultBg = colours.brown, off = colours.blue, info = colours.lightBlue,
  accent = colours.cyan, held = colours.purple, head = colours.pink, orange = colours.orange,
}
UI.C = C

UI.PALETTE = {
  [colours.black]     = 0x0b0f14, -- page background
  [colours.grey]      = 0x1a222c, -- tile background
  [colours.lightGrey] = 0x8b949e, -- dim text (healthy things are dim)
  [colours.white]     = 0xe6edf3, -- bright text
  [colours.green]     = 0x2b6a48, -- healthy sparkline
  [colours.lime]      = 0x3fb950, -- healthy, emphasised
  [colours.yellow]    = 0xe3b341, -- warning
  [colours.magenta]   = 0x3b2f12, -- warning tile background
  [colours.red]       = 0xff5f56, -- fault
  [colours.brown]     = 0x4a1716, -- fault tile background
  [colours.blue]      = 0x3d5a80, -- switched off
  [colours.lightBlue] = 0x79c0ff, -- info
  [colours.cyan]      = 0x39c5cf, -- accent / buttons
  [colours.purple]    = 0xa371f7, -- held by a rule or load shedding
  [colours.pink]      = 0x243040, -- header background
  [colours.orange]    = 0xdb6d28,
}

function UI.applyPalette(t)
  if not t.setPaletteColour then return end
  for c, rgb in pairs(UI.PALETTE) do pcall(t.setPaletteColour, c, rgb) end
end

-- Text scale for a monitor: the largest of 5, 4.5 ... 0.5 that still leaves at least
-- minCols x minRows characters. Block counts come from the current size, using CC's
-- formula chars = round((blocks - 5/16) * 64 / (6 or 9 * scale)). Only calls
-- setTextScale when the scale changes (a change fires monitor_resize).
function UI.autoScale(mon, minCols, minRows, fixed)
  local okS, cur = pcall(mon.getTextScale)
  if not okS or type(cur) ~= "number" then cur = 1 end
  local w, h = mon.getSize()
  local bx = math.floor(w * 6 * cur / 64 + 0.3125 + 0.5)
  local by = math.floor(h * 9 * cur / 64 + 0.3125 + 0.5)
  local pick = type(fixed) == "number" and fixed or 0.5
  if type(fixed) ~= "number" then
    for s = 5, 0.5, -0.5 do
      local cols = math.floor((bx - 0.3125) * 64 / (6 * s) + 0.5)
      local rows = math.floor((by - 0.3125) * 64 / (9 * s) + 0.5)
      if cols >= minCols and rows >= minRows then pick = s; break end
    end
  end
  if pick ~= cur then pcall(mon.setTextScale, pick) end
  return pick
end

function UI.resetPalette(t)
  if not t.setPaletteColour then return end
  for i = 0, 15 do
    local c = 2 ^ i
    pcall(t.setPaletteColour, c, term.nativePaletteColour(c))
  end
end

---------------------------------------------------------------- canvas

local blit = colours.toBlit
local Canvas = {}
Canvas.__index = Canvas

function UI.canvas(w, h, bg)
  local c = setmetatable({ w = w, h = h, bgc = bg or C.bg, rows = {}, last = {}, hits = {} }, Canvas)
  c:clear()
  return c
end

function Canvas:clear(bg)
  local b = blit(bg or self.bgc)
  local f = blit(C.text)
  for y = 1, self.h do
    local t, fg, bgr = {}, {}, {}
    for x = 1, self.w do t[x] = " "; fg[x] = f; bgr[x] = b end
    self.rows[y] = { t = t, f = fg, b = bgr }
  end
  self.hits = {}
end

function Canvas:write(x, y, s, fg, bg)
  local r = self.rows[y]
  if not r then return end
  s = tostring(s)
  local f = fg and blit(fg)
  local b = bg and blit(bg)
  for i = 1, #s do
    local cx = x + i - 1
    if cx >= 1 and cx <= self.w then
      r.t[cx] = s:sub(i, i)
      if f then r.f[cx] = f end
      if b then r.b[cx] = b end
    end
  end
end

function Canvas:fill(x, y, w, h, bg, ch, fg)
  local line = (ch or " "):rep(w)
  for yy = y, y + h - 1 do self:write(x, yy, line, fg or C.text, bg) end
end

-- Right-aligned text ending at column x2.
function Canvas:writeR(x2, y, s, fg, bg) s = tostring(s); self:write(x2 - #s + 1, y, s, fg, bg) end

-- Register a touch area; views call hit(x, y) on monitor_touch / mouse_click.
function Canvas:area(x, y, w, h, action) self.hits[#self.hits + 1] = { x, y, x + w - 1, y + h - 1, action } end

function Canvas:hit(x, y)
  for i = #self.hits, 1, -1 do
    local a = self.hits[i]
    if x >= a[1] and x <= a[3] and y >= a[2] and y <= a[4] then return a[5] end
  end
end

-- Push changed rows to a terminal/monitor/window.
function Canvas:present(t)
  for y = 1, self.h do
    local r = self.rows[y]
    local s, f, b = table.concat(r.t), table.concat(r.f), table.concat(r.b)
    local key = s .. f .. b
    if self.last[y] ~= key then
      t.setCursorPos(1, y)
      t.blit(s, f, b)
      self.last[y] = key
    end
  end
end

function Canvas:invalidate() self.last = {} end

---------------------------------------------------------------- sparkline

-- Teletext glyphs 128..159 are 2x3 pixel cells: bits 1,2 (top), 4,8 (middle), 16 (bottom-left).
-- The bottom-right pixel has no bit, so cells using it are drawn inverted.
local BIT = { [0] = 1, 2, 4, 8, 16, 32 }

function Canvas:cell(x, y, bits, fg, bg)
  if bits >= 32 then
    self:write(x, y, string.char(128 + (63 - bits)), bg, fg)
  else
    self:write(x, y, string.char(128 + bits), fg, bg)
  end
end

-- Bar sparkline of `series` (oldest first) in a w x h character box (2w x 3h pixels).
function Canvas:spark(x, y, w, h, series, fg, bg, maxv)
  local cols, n = 2 * w, #series
  local vals, m = {}, maxv or 0
  for i = 1, cols do
    local v = 0
    if n > 0 then
      local a = math.floor((i - 1) * n / cols) + 1
      local b = math.max(a, math.floor(i * n / cols))
      local s = 0
      for j = a, b do s = s + (series[j] or 0) end
      v = s / (b - a + 1)
    end
    vals[i] = v
    if v > m then m = v end
  end
  local px = 3 * h
  local hts = {}
  for i = 1, cols do
    local v = vals[i]
    hts[i] = (m > 0 and v > 0) and math.max(1, math.floor(v / m * px + 0.5)) or 0
  end
  for cy = 1, h do
    for cx = 1, w do
      local bits = 0
      for py = 0, 2 do
        local fromBottom = px - ((cy - 1) * 3 + py)
        for pxx = 0, 1 do
          if hts[(cx - 1) * 2 + pxx + 1] >= fromBottom then bits = bits + BIT[py * 2 + pxx] end
        end
      end
      self:cell(x + cx - 1, y + cy - 1, bits, fg, bg)
    end
  end
end

-- Horizontal bar: frac 0..1 over w cells.
function Canvas:bar(x, y, w, frac, fg, bg)
  frac = math.max(0, math.min(1, frac or 0))
  local full = math.floor(frac * w + 0.5)
  self:write(x, y, (" "):rep(full), fg, fg)
  self:write(x + full, y, (" "):rep(w - full), bg, bg)
end

-- Clickable label like "[ ON ]". Optional h (rows, label on the middle one) and
-- minW (padded width) make bigger touch targets.
function Canvas:button(x, y, label, fg, bg, action, h, minW)
  h = h or 1
  local s = " " .. label .. " "
  local wd = math.max(#s, minW or 0)
  local left = math.floor((wd - #s) / 2)
  s = (" "):rep(left) .. s .. (" "):rep(wd - #s - left)
  if h > 1 then self:fill(x, y, wd, h, bg) end
  self:write(x, y + math.floor((h - 1) / 2), s, fg, bg)
  self:area(x, y, wd, h, action)
  return wd
end

---------------------------------------------------------------- status styling

-- Returns glyph, glyph colour, text colour, tile background for a module summary.
-- Healthy is dim; anything needing attention is bright.
function UI.style(m)
  local st = m.st
  if st == "offline" then return "x", C.fault, C.text, C.faultBg end
  if st == "fault" or (m.sev or 0) >= 2 then return "!", C.fault, C.text, C.faultBg end
  if st == "stale" or (m.sev or 0) == 1 then return "?", C.warn, C.text, C.warnBg end
  if st == "off" then
    if m.why == "rule" or m.why == "shed" then return "-", C.held, C.dim, C.tile end
    return "-", C.off, C.dim, C.tile
  end
  if st == "idle" then return string.char(7), C.dim, C.dim, C.tile end
  return string.char(7), C.ok, C.dim, C.tile
end

UI.fmt = util.fmt

return UI
