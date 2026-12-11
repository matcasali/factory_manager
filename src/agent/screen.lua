-- Per-factory status screen, drawn by the agent itself on an attached monitor.
-- Works without the hub: rates are computed locally from the agent's own counters.
local util = require("lib.util")
local UI = require("lib.ui")
local C = UI.C

local S = {}

local SAMPLES = 13 -- ~1 minute of history at 5 s reports

local function findMonitor()
  return util.findName(function(n) return peripheral.hasType(n, "monitor") end)
end

-- Rates per minute between samples i and j of a ring of (time, counters) samples.
local function rates(hist, i, j)
  local a, b = hist[i or 1], hist[j or #hist]
  local out = {}
  if not a or a == b then return out end
  local dt = (b.t - a.t) / 60000
  if dt <= 0 then return out end
  for k, v in pairs(b.c) do
    local d = v - (a.c[k] or v)
    if d >= 0 then out[k] = d / dt end
  end
  return out
end

local function draw(mon, opts, hist)
  local w, h = mon.getSize()
  local cv = S.cv
  if not cv or cv.w ~= w or cv.h ~= h then cv = UI.canvas(w, h, C.bg); S.cv = cv; mon.clear() end
  cv:clear()
  local s = opts.get()
  local rep = s.report or {}
  local m = { st = rep.state or "idle", sev = #(rep.flags or {}) > 0 and 1 or 0 }
  local glyph, gcol = UI.style(m)

  cv:fill(1, 1, w, 1, C.head)
  cv:write(2, 1, util.trunc(opts.label, w - 2), C.text, C.head)
  cv:write(2, 2, glyph .. " " .. (rep.state or "starting"):upper(), gcol)
  local sw = ("want %s  is %s"):format(s.desired and "ON" or "OFF",
    s.actual == nil and "?" or (s.actual and "ON" or "OFF"))
  cv:writeR(w - 1, 2, sw, s.fault and C.fault or C.dim)

  local y = 4
  -- now = the last report, avg = about the last minute
  local r = rates(hist)
  local n = #hist >= 2 and rates(hist, #hist - 1, #hist) or r
  local function fmt(k, v) return k:find("^fe:") and (util.fmt(v / 1200) .. " FE/t") or (util.fmt(v) .. "/m") end
  for _, k in ipairs(util.sortedKeys(r, function(a, b) return (r[a] or 0) > (r[b] or 0) end)) do
    if y > h - 3 then break end
    local nowTxt, avgTxt = fmt(k, n[k] or 0), fmt(k, r[k])
    local room = w - 2 - #nowTxt - 1
    if room - #avgTxt - 1 >= 8 then
      cv:writeR(w - 2 - #nowTxt, y, avgTxt, C.dim)
      room = room - #avgTxt - 1
    end
    cv:write(2, y, util.trunc(util.shortKey(k), room - 1), C.dim)
    cv:writeR(w - 1, y, nowTxt, (n[k] or 0) > 0 and C.text or C.dim)
    y = y + 1
  end

  local g = rep.gauges or {}
  if g.energy_max and g.energy_max > 0 and y <= h - 2 then
    y = y + 1
    local frac = g.energy / g.energy_max
    cv:write(2, y, ("Energy %3d%%"):format(math.floor(frac * 100)), C.dim)
    cv:bar(14, y, math.max(1, w - 15), frac, frac < 0.1 and C.fault or C.ok, C.tile)
    y = y + 1
  end

  if rep.flags and #rep.flags > 0 then
    cv:write(2, h - 1, util.trunc(table.concat(rep.flags, " "), w - 2), C.warn)
  end
  local hubTxt
  if not s.hubId then hubTxt = "hub: searching"
  elseif s.lastHub then hubTxt = "hub #" .. s.hubId .. " " .. util.fmtDur((util.now() - s.lastHub) / 1000) .. " ago"
  else hubTxt = "hub #" .. s.hubId end
  cv:write(2, h, util.trunc(hubTxt, w - 2), C.dim)
  cv:present(mon)
end

function S.run(opts)
  local hist = {}
  local name, mon
  local function attach()
    name = findMonitor()
    mon = name and peripheral.wrap(name)
    if mon then
      UI.autoScale(mon, 36, 14)
      UI.applyPalette(mon)
      S.cv = nil
    end
  end
  attach()
  while true do
    local ev, a = os.pullEvent()
    if ev == "fm_report" then
      local s = opts.get()
      if s.report then
        hist[#hist + 1] = { t = util.now(), c = util.copy(s.report.counters) }
        if #hist > SAMPLES then table.remove(hist, 1) end
      end
      if mon then
        local ok, err = pcall(draw, mon, opts, hist)
        if not ok then util.warn("screen:", err); attach() end
      end
    elseif ev == "peripheral" or ev == "peripheral_detach" or ev == "monitor_resize" then
      attach()
    end
  end
end

return S
