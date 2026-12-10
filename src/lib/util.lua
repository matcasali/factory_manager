-- Shared helpers: safe peripheral calls, formatting, table merging, logging.
local M = {}

---------------------------------------------------------------- peripherals

-- pcall a method on a named peripheral. Returns ok, results...
-- A detached peripheral or missing method gives false, err instead of crashing.
function M.call(name, method, ...)
  if not name or not peripheral.isPresent(name) then return false, "missing peripheral " .. tostring(name) end
  return pcall(peripheral.call, name, method, ...)
end

-- Like call, but returns only the first result or nil (plus err).
function M.get(name, method, ...)
  local r = table.pack(M.call(name, method, ...))
  if r[1] then return r[2], r[3] end
  return nil, r[2]
end

local methodCache = {}
function M.hasMethod(name, method)
  local m = methodCache[name]
  if not m then
    m = {}
    local ok, list = pcall(peripheral.getMethods, name)
    if ok and list then for _, v in ipairs(list) do m[v] = true end end
    methodCache[name] = m
  end
  return m[method] == true
end
function M.forgetMethods(name) if name then methodCache[name] = nil else methodCache = {} end end

-- True if any of the peripheral's types matches the Lua pattern (case-insensitive).
function M.typeMatches(name, pattern)
  local types = { peripheral.getType(name) }
  for _, t in ipairs(types) do
    if type(t) == "string" and t:lower():find(pattern) then return true end
  end
  return false
end

function M.hasType(name, typ)
  return peripheral.hasType and peripheral.hasType(name, typ) or M.typeMatches(name, "^" .. typ .. "$")
end

-- First peripheral name satisfying pred(name), preferring `preferred` if valid.
function M.findName(pred, preferred)
  if preferred and preferred ~= "auto" then
    if peripheral.isPresent(preferred) then return preferred end
    return nil
  end
  for _, n in ipairs(peripheral.getNames()) do
    if pred(n) then return n end
  end
end

function M.findAll(pred)
  local out = {}
  for _, n in ipairs(peripheral.getNames()) do if pred(n) then out[#out + 1] = n end end
  table.sort(out)
  return out
end

---------------------------------------------------------------- tables

function M.copy(t)
  if type(t) ~= "table" then return t end
  local r = {}
  for k, v in pairs(t) do r[k] = M.copy(v) end
  return r
end

-- Deep merge `over` onto a copy of `base`. In `over`, a value of `false` on a
-- table-valued key removes that key; arrays (tables with [1]) replace wholesale.
function M.merge(base, over)
  local r = M.copy(base) or {}
  if type(over) ~= "table" then return r end
  for k, v in pairs(over) do
    if v == false and type(r[k]) == "table" then
      r[k] = nil
    elseif type(v) == "table" and type(r[k]) == "table" and v[1] == nil and next(v) ~= nil then
      r[k] = M.merge(r[k], v)
    else
      r[k] = M.copy(v)
    end
  end
  return r
end

function M.sortedKeys(t, cmp)
  local ks = {}
  for k in pairs(t) do ks[#ks + 1] = k end
  table.sort(ks, cmp or function(a, b) return tostring(a) < tostring(b) end)
  return ks
end

function M.count(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end

function M.split(s, sep)
  local out = {}
  for part in (s .. sep):gmatch("(.-)" .. sep:gsub("%p", "%%%0")) do out[#out + 1] = part end
  return out
end

function M.words(s)
  local out = {}
  for w in s:gmatch("%S+") do out[#out + 1] = w end
  return out
end

---------------------------------------------------------------- labels

-- "metals/ore/crusher" -> group "metals/ore", name "crusher"
function M.splitLabel(label)
  local g, n = label:match("^(.*)/([^/]+)$")
  if g then return g, n end
  return "", label
end

-- Ancestors of a label from the top: "a/b/c" -> {"a", "a/b"}
function M.ancestors(label)
  local out, acc = {}, nil
  local parts = M.split(label, "/")
  for i = 1, #parts - 1 do
    acc = acc and (acc .. "/" .. parts[i]) or parts[i]
    out[#out + 1] = acc
  end
  return out
end

---------------------------------------------------------------- formatting

local SUFFIX = { { 1e12, "T" }, { 1e9, "G" }, { 1e6, "M" }, { 1e3, "k" } }

function M.fmt(n, digits)
  if n == nil then return "-" end
  if n ~= n then return "nan" end
  local a = math.abs(n)
  for _, s in ipairs(SUFFIX) do
    if a >= s[1] then
      local v = n / s[1]
      return (math.abs(v) >= 100 and ("%d"):format(math.floor(v + 0.5)) or ("%." .. (digits or 1) .. "f"):format(v)) .. s[2]
    end
  end
  if a >= 100 or a == math.floor(a) then return ("%d"):format(math.floor(n + 0.5)) end
  return ("%." .. (digits or 1) .. "f"):format(n)
end

function M.fmtDur(s)
  if not s or s ~= s or s == math.huge then return "--" end
  s = math.floor(math.abs(s))
  if s < 60 then return s .. "s" end
  if s < 3600 then return math.floor(s / 60) .. "m" end
  if s < 86400 then return ("%dh%02dm"):format(math.floor(s / 3600), math.floor(s % 3600 / 60)) end
  return ("%dd%02dh"):format(math.floor(s / 86400), math.floor(s % 86400 / 3600))
end

-- "item:minecraft:iron_ingot" -> "iron_ingot"; "fe:in" -> "FE in"
function M.shortKey(key)
  local kind, rest = key:match("^(%w+):(.*)$")
  if not kind then return key end
  if kind == "fe" then return "FE " .. rest end
  local name = rest:match(":([^:]+)$") or rest
  if kind == "fluid" then return name .. " (mB)" end
  if kind == "chem" then return name .. " (chem)" end
  return name
end

-- Format a per-minute counter rate in a sensible unit: FE counters as FE/t.
function M.fmtRate(key, perMin)
  if key:find("^fe:") then return M.fmt((perMin or 0) / 1200) .. " FE/t" end
  return M.fmt(perMin or 0) .. "/m"
end

-- "50k" -> 50000, "1.5M" -> 1500000
function M.parseNum(s)
  if type(s) == "number" then return s end
  if type(s) ~= "string" then return nil end
  local n, suf = s:lower():match("^([%d%.]+)([kmgt]?)$")
  n = tonumber(n)
  if not n then return nil end
  local mul = ({ k = 1e3, m = 1e6, g = 1e9, t = 1e12 })[suf] or 1
  return n * mul
end

function M.trunc(s, w)
  s = tostring(s)
  if #s <= w then return s end
  if w <= 1 then return s:sub(1, w) end
  return s:sub(1, w - 1) .. "~"
end

-- Word-wrap to lines of at most w characters (long words are split).
function M.wrap(s, w)
  local out, line = {}, ""
  w = math.max(1, w)
  for word in tostring(s):gmatch("%S+") do
    while #word > w do
      if line ~= "" then out[#out + 1] = line; line = "" end
      out[#out + 1] = word:sub(1, w)
      word = word:sub(w + 1)
    end
    if line == "" then line = word
    elseif #line + 1 + #word <= w then line = line .. " " .. word
    else out[#out + 1] = line; line = word end
  end
  if line ~= "" or #out == 0 then out[#out + 1] = line end
  return out
end

function M.pad(s, w) s = M.trunc(s, w); return s .. (" "):rep(w - #s) end
function M.rpad(s, w) s = M.trunc(s, w); return (" "):rep(w - #s) .. s end

function M.now() return os.epoch("utc") end

---------------------------------------------------------------- logging

-- Small ring-buffer logger. Writes to a window if one is set, else to the
-- current terminal. Also appends errors to /fm/log.txt (truncated at 32 KB).
local logLines, logTarget = {}, nil
M.logLines = logLines

function M.setLogTarget(win) logTarget = win end

function M.log(level, ...)
  local parts = {}
  for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
  local line = os.date("%H:%M:%S") .. " " .. level .. " " .. table.concat(parts, " ")
  logLines[#logLines + 1] = line
  if #logLines > 200 then table.remove(logLines, 1) end
  local t = logTarget
  if t then
    local _, h = t.getSize()
    t.scroll(1)
    t.setCursorPos(1, h)
    t.setTextColour(level == "E" and colours.red or level == "W" and colours.yellow or colours.lightGrey)
    t.write(line)
  end
  if level == "E" then
    pcall(function()
      if fs.exists("/fm/log.txt") and fs.getSize("/fm/log.txt") > 32768 then fs.delete("/fm/log.txt") end
      local h = fs.open("/fm/log.txt", "a")
      if h then h.writeLine(line); h.close() end
    end)
  end
end

function M.info(...) M.log("I", ...) end
function M.warn(...) M.log("W", ...) end
function M.err(...) M.log("E", ...) end

return M
