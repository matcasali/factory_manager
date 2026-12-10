-- Multi-computer CC:Tweaked simulator for integration tests (virtual time, mock peripherals).
-- Runs on Cobalt (the Lua VM inside CC:Tweaked) via Run.java; the working directory must be
-- the extracted data/computercraft/lua folder of the CC:Tweaked jar so the real ROM APIs load.
-- arg[1] = src directory, arg[2] = output directory, arg[3] = tests directory, arg[4] = "-v" for verbose
SRC = arg[1]
VERBOSE = arg[4] == "-v"

---------------------------------------------------------------- real ROM APIs
fs = { exists = __exists, isDir = __isdir }
function loadfile(path, mode, env)
  local s = __readfile(path)
  if not s then return nil, "not found: " .. path end
  return load(s, "@" .. path, mode or "t", env or _G)
end
do
  local loaded = {}
  function require(name)
    if loaded[name] then return loaded[name] end
    local p = "rom/modules/main/" .. name:gsub("%.", "/")
    local fn = loadfile(p .. ".lua") or assert(loadfile(p .. "/init.lua"))
    loaded[name] = fn() or true
    return loaded[name]
  end
end
os = { pullEventRaw = coroutine.yield, pullEvent = coroutine.yield }
local function loadAPI(path)
  local env = setmetatable({}, { __index = _G })
  local fn = assert(loadfile(path, "t", env))
  fn()
  local api = {}
  for k, v in pairs(env) do api[k] = v end
  return api
end
colors = loadAPI("rom/apis/colors.lua")
colours = loadAPI("rom/apis/colours.lua")
textutils = loadAPI("rom/apis/textutils.lua")
parallel = loadAPI("rom/apis/parallel.lua")
keys = { up = 200, down = 208, backspace = 14, enter = 28, pageUp = 201, pageDown = 209 }

SIM = { now = 1800000000000, computers = {}, traffic = 0, injected = {} }

local function deepcopy(v, seen)
  if type(v) ~= "table" then return v end
  seen = seen or {}
  if seen[v] then error("recursive table in message") end
  seen[v] = true
  local r = {}
  for k, x in pairs(v) do r[deepcopy(k, seen)] = deepcopy(x, seen) end
  seen[v] = nil
  return r
end
SIM.deepcopy = deepcopy

---------------------------------------------------------------- mock fs
local function norm(p)
  p = ("/" .. tostring(p)):gsub("\\", "/")
  local parts = {}
  for seg in p:gmatch("[^/]+") do
    if seg == ".." then table.remove(parts) elseif seg ~= "." then parts[#parts + 1] = seg end
  end
  return table.concat(parts, "/")
end

local function makeFs(c)
  local files, dirs = c.files, c.dirs
  local F = {}
  local function isDir(p)
    p = norm(p)
    if p == "" or dirs[p] then return true end
    local pre = p .. "/"
    for k in pairs(files) do if k:sub(1, #pre) == pre then return true end end
    return false
  end
  F.isDir = isDir
  function F.exists(p) p = norm(p); return files[p] ~= nil or isDir(p) end
  function F.makeDir(p) p = norm(p); dirs[p] = true end
  function F.combine(...) return norm(table.concat({ ... }, "/")) end
  function F.getDir(p) p = norm(p); return p:match("^(.*)/[^/]*$") or "" end
  function F.getName(p) p = norm(p); return p:match("([^/]*)$") end
  function F.getSize(p) return #(files[norm(p)] or "") end
  function F.getFreeSpace() return 1e6 end
  function F.isReadOnly() return false end
  function F.list(p)
    p = norm(p)
    local pre = p == "" and "" or (p .. "/")
    local set = {}
    for k in pairs(files) do
      if k:sub(1, #pre) == pre then set[k:sub(#pre + 1):match("^[^/]+")] = true end
    end
    for k in pairs(dirs) do
      if k:sub(1, #pre) == pre and #k > #pre then set[k:sub(#pre + 1):match("^[^/]+")] = true end
    end
    local out = {}
    for k in pairs(set) do out[#out + 1] = k end
    table.sort(out)
    return out
  end
  function F.delete(p)
    p = norm(p)
    files[p] = nil; dirs[p] = nil
    local pre = p .. "/"
    for k in pairs(files) do if k:sub(1, #pre) == pre then files[k] = nil end end
    for k in pairs(dirs) do if k:sub(1, #pre) == pre then dirs[k] = nil end end
  end
  function F.move(a, b)
    a, b = norm(a), norm(b)
    if F.exists(b) then error("/" .. b .. ": File exists", 2) end
    if not F.exists(a) then error("/" .. a .. ": No such file", 2) end
    if files[a] then files[b] = files[a]; files[a] = nil; return end
    local pre = a .. "/"
    local moves = {}
    for k, v in pairs(files) do if k:sub(1, #pre) == pre then moves[k] = v end end
    for k, v in pairs(moves) do files[k] = nil; files[b .. "/" .. k:sub(#pre + 1)] = v end
    dirs[a] = nil; dirs[b] = true
  end
  function F.copy(a, b)
    a, b = norm(a), norm(b)
    if files[a] then files[b] = files[a]; return end
    local pre = a .. "/"
    for k, v in pairs(files) do if k:sub(1, #pre) == pre then files[b .. "/" .. k:sub(#pre + 1)] = v end end
  end
  function F.open(p, mode)
    p = norm(p)
    if mode:sub(1, 1) == "r" then
      local data = files[p]
      if not data then return nil, "/" .. p .. ": No such file" end
      local pos = 1
      return {
        readAll = function() local s = data:sub(pos); pos = #data + 1; return s end,
        readLine = function()
          if pos > #data then return nil end
          local e = data:find("\n", pos, true)
          local l = data:sub(pos, (e or #data + 1) - 1)
          pos = (e or #data) + 1
          return l
        end,
        close = function() end,
      }
    end
    if isDir(p) then return nil, "is a directory" end
    local buf = { mode:sub(1, 1) == "a" and (files[p] or "") or "" }
    files[p] = buf[1]
    return {
      write = function(s) buf[#buf + 1] = tostring(s) end,
      writeLine = function(s) buf[#buf + 1] = tostring(s) .. "\n" end,
      flush = function() files[p] = table.concat(buf) end,
      close = function() files[p] = table.concat(buf) end,
    }
  end
  return F
end

---------------------------------------------------------------- mock terminals
function SIM.makeTerm(w, h, rec)
  local T = { w = w, h = h, x = 1, y = 1, rows = {} }
  local function row(y) T.rows[y] = T.rows[y] or (" "):rep(T.w); return T.rows[y] end
  local t = {}
  function t.getSize() return T.w, T.h end
  function t.setCursorPos(x, y) T.x, T.y = x, y end
  function t.getCursorPos() return T.x, T.y end
  function t.write(s)
    s = tostring(s)
    if rec and T.y >= 1 and T.y <= T.h then
      local r = row(T.y)
      local pre = r:sub(1, T.x - 1)
      if #pre < T.x - 1 then pre = pre .. (" "):rep(T.x - 1 - #pre) end
      T.rows[T.y] = (pre .. s .. r:sub(T.x + #s)):sub(1, T.w)
    end
    T.x = T.x + #s
  end
  function t.blit(s, f, b)
    assert(#s == #f and #f == #b, "blit length mismatch " .. #s .. "/" .. #f .. "/" .. #b)
    for i = 1, #f do assert(f:sub(i, i):match("[0-9a-f]") and b:sub(i, i):match("[0-9a-f]"), "bad blit colour") end
    t.write(s)
  end
  function t.clear() T.rows = {} end
  function t.clearLine() T.rows[T.y] = nil end
  function t.scroll(n) for _ = 1, n do table.remove(T.rows, 1) end end
  for _, k in ipairs({ "setTextColour", "setTextColor", "setBackgroundColour", "setBackgroundColor", "setCursorBlink",
    "setPaletteColour", "setPaletteColor", "setVisible", "redraw", "restoreCursor" }) do t[k] = function() end end
  function t.getTextColour() return colours.white end
  function t.getBackgroundColour() return colours.black end
  t.getTextColor, t.getBackgroundColor = t.getTextColour, t.getBackgroundColour
  function t.isColour() return true end
  t.isColor = t.isColour
  function t.nativePaletteColour() return 0, 0, 0 end
  function t.setTextScale(s)
    if T.scaleSize then T.w, T.h = T.scaleSize(s) end
  end
  function t.getTextScale() return 0.5 end
  function t.dump()
    local out = {}
    for y = 1, T.h do out[y] = (T.rows[y] or ""):gsub("[\128-\159]", "#"):gsub("[\1-\31]", "*") end
    return table.concat(out, "\n")
  end
  t._T = T
  return t
end

---------------------------------------------------------------- computers

local REBOOT = setmetatable({}, { __tostring = function() return "REBOOT" end })

function SIM.computer(id, label, opts)
  local c = { id = id, label = label, files = {}, dirs = {}, queue = {}, timers = {}, nextTimer = 1,
    peripherals = {}, open = false, rs = {}, out = {}, boots = 0, program = opts and opts.program or "/startup.lua" }
  c.fs = makeFs(c)
  SIM.computers[id] = c
  return c
end

function SIM.writeFile(c, path, data) c.files[norm(path)] = data end
function SIM.copyTree(c, src, dst)
  for _, n in ipairs(__list(src)) do
    local full = src .. "/" .. n
    if __isdir(full) then SIM.copyTree(c, full, dst .. "/" .. n)
    else c.files[norm(dst .. "/" .. n)] = __readfile(full) end
  end
end

local function deliver(to, ev)
  local c = SIM.computers[to]
  if c and c.open and c.alive then
    c.queue[#c.queue + 1] = ev
  end
end

function SIM.rednetSend(from, to, msg, proto)
  SIM.traffic = SIM.traffic + 1
  if SIM.tap then SIM.tap(from, to, msg, proto) end
  deliver(to, table.pack("rednet_message", from, deepcopy(msg), proto))
end

local function buildEnv(c)
  local env = {}
  local F = c.fs
  for _, k in ipairs({ "assert", "error", "ipairs", "next", "pairs", "pcall", "rawequal", "rawget", "rawset", "rawlen",
    "select", "setmetatable", "getmetatable", "tonumber", "tostring", "type", "xpcall", "load", "unpack",
    "string", "table", "math", "coroutine", "bit32", "debug", "utf8", "_VERSION" }) do env[k] = _G[k] end
  env._G = env
  env.colours, env.colors, env.textutils, env.parallel, env.keys = colours, colors, textutils, parallel, keys
  env.fs = F

  local function log(...)
    local p = {}
    for i = 1, select("#", ...) do p[i] = tostring((select(i, ...))) end
    local line = table.concat(p, " ")
    c.out[#c.out + 1] = line
    if VERBOSE then print(("[%d] %s"):format(c.id, line)) end
  end
  env.print = log
  env.write = function(s) log(s) end
  env.printError = log

  local OS = {}
  env.os = OS
  OS.getComputerID = function() return c.id end
  OS.computerID = OS.getComputerID
  OS.getComputerLabel = function() return c.label end
  OS.computerLabel = OS.getComputerLabel
  OS.setComputerLabel = function(l) c.label = l end
  OS.epoch = function() return SIM.now end
  OS.clock = function() return (SIM.now - c.bootAt) / 1000 end
  OS.time = function() return 12.0 end
  OS.day = function() return 1 end
  OS.date = function(fmt, t)
    t = t or SIM.now / 1000
    local s = math.floor(t) % 86400
    return (fmt or "%c"):gsub("%%H", ("%02d"):format(math.floor(s / 3600))):gsub("%%M", ("%02d"):format(math.floor(s % 3600 / 60))):gsub("%%S", ("%02d"):format(s % 60))
  end
  OS.startTimer = function(sec)
    local id = c.nextTimer
    c.nextTimer = id + 1
    c.timers[id] = SIM.now + math.max(50, math.floor((sec or 0) * 1000 / 50 + 0.5) * 50)
    return id
  end
  OS.cancelTimer = function(id) c.timers[id] = nil end
  OS.queueEvent = function(...) c.queue[#c.queue + 1] = deepcopy(table.pack(...)) end
  OS.pullEventRaw = coroutine.yield
  OS.pullEvent = function(f)
    local ev = table.pack(coroutine.yield(f))
    if ev[1] == "terminate" then error("Terminated", 0) end
    return table.unpack(ev, 1, ev.n)
  end
  OS.reboot = function() c.rebootPending = true; while true do coroutine.yield() end end
  OS.shutdown = OS.reboot
  env.sleep = function(sec)
    local t = OS.startTimer(sec)
    repeat local _, id = OS.pullEvent("timer") until id == t
  end
  env.read = function() while true do coroutine.yield("__never") end end

  -- peripherals
  local P = {}
  env.peripheral = P
  local function get(n) return c.peripherals[n] end
  function P.getNames()
    local out = {}
    for k in pairs(c.peripherals) do out[#out + 1] = k end
    table.sort(out)
    return out
  end
  function P.isPresent(n) return get(n) ~= nil end
  function P.getType(n) local p = get(n); if p then return table.unpack(p.types) end end
  function P.hasType(n, t)
    local p = get(n)
    if not p then return nil end
    for _, x in ipairs(p.types) do if x == t then return true end end
    return false
  end
  function P.getMethods(n)
    local p = get(n)
    if not p then return nil end
    local out = {}
    for k in pairs(p.methods) do out[#out + 1] = k end
    return out
  end
  function P.call(n, m, ...)
    local p = get(n)
    if not p then error("No such peripheral", 2) end
    local f = p.methods[m]
    if not f then error("No such method " .. m, 2) end
    if p.mainThread ~= false then
      -- main-thread methods take a tick in CC: model that as a yield
      local t = OS.startTimer(0.05)
      repeat local _, id = OS.pullEvent("timer") until id == t
    end
    return f(...)
  end
  function P.wrap(n)
    local p = get(n)
    if not p then return nil end
    local w = {}
    for k, f in pairs(p.methods) do w[k] = function(...) return f(...) end end
    return w
  end
  function P.find(t, filter)
    local out = {}
    for _, n in ipairs(P.getNames()) do
      if P.hasType(n, t) and (not filter or filter(n, P.wrap(n))) then out[#out + 1] = P.wrap(n) end
    end
    return table.unpack(out)
  end

  -- rednet
  local RN = {}
  env.rednet = RN
  RN.open = function(n) assert(get(n), "no modem " .. tostring(n)); c.open = true end
  RN.close = function() c.open = false end
  RN.isOpen = function() return c.open end
  RN.send = function(to, msg, proto) assert(c.open, "rednet not open"); SIM.rednetSend(c.id, to, msg, proto); return true end
  RN.broadcast = function(msg, proto)
    assert(c.open, "rednet not open")
    for id in pairs(SIM.computers) do if id ~= c.id then SIM.rednetSend(c.id, id, msg, proto) end end
  end

  -- redstone
  local RS = {}
  env.redstone, env.rs = RS, RS
  RS.getSides = function() return { "top", "bottom", "left", "right", "front", "back" } end
  RS.setAnalogOutput = function(s, n) c.rs[s] = n end
  RS.getAnalogOutput = function(s) return c.rs[s] or 0 end
  RS.setOutput = function(s, b) c.rs[s] = b and 15 or 0 end
  RS.getOutput = function(s) return (c.rs[s] or 0) > 0 end
  RS.getInput = function() return false end

  -- term / window
  local native = SIM.makeTerm(c.termW or 51, c.termH or 19, c.recordTerm)
  c.native = native
  local current = native
  env.term = setmetatable({
    current = function() return current end,
    native = function() return native end,
    redirect = function(t) local o = current; current = t; return o end,
    nativePaletteColour = function() return 0, 0, 0 end,
  }, { __index = function(_, k) return current[k] end })
  -- Windows keep their own buffer and copy changed rows onto the parent at (x, y).
  env.window = { create = function(parent, x, y, w, h)
    local t = SIM.makeTerm(w, h, true)
    local T = t._T
    local function flush(r)
      if r >= 1 and r <= T.h then parent.setCursorPos(x, y + r - 1); parent.write(T.rows[r] or (" "):rep(T.w)) end
    end
    local function flushAll() for r = 1, T.h do flush(r) end end
    local write, clear, clearLine, scroll = t.write, t.clear, t.clearLine, t.scroll
    t.write = function(str) local r = T.y; write(str); flush(r) end
    t.clear = function() clear(); flushAll() end
    t.clearLine = function() local r = T.y; clearLine(); flush(r) end
    t.scroll = function(n) scroll(n); flushAll() end
    return t
  end }

  -- loading
  local function loadf(path, mode, e)
    local data = c.files[norm(path)]
    if not data then return nil, "File not found: " .. path end
    return load(data, "@/" .. norm(path), "t", e or env)
  end
  env.loadfile = loadf
  env.dofile = function(path)
    local fn = assert(loadf(path))
    return fn()
  end
  env.package = { path = "?.lua;?/init.lua", loaded = {} }
  env.require = function(name)
    local L = env.package.loaded
    if L[name] ~= nil then return L[name] end
    local fname = name:gsub("%.", "/")
    for pat in env.package.path:gmatch("[^;]+") do
      local p = norm((pat:gsub("%?", fname)))
      if c.files[p] then
        local fn = assert(loadf(p))
        local r = fn(name, p)
        L[name] = r == nil and true or r
        return L[name]
      end
    end
    error("module '" .. name .. "' not found", 2)
  end
  env.shell = {
    run = function(path, ...)
      local fn, err = loadf(path)
      if not fn then log("shell.run: " .. tostring(err)); return false end
      local ok, e = pcall(fn, ...)
      if not ok then
        if e == REBOOT then error(REBOOT, 0) end
        log("ERROR " .. tostring(e)); c.crashed = tostring(e); return false
      end
      return true
    end,
    getRunningProgram = function() return c.program end,
  }
  env.http = SIM.http
  return env
end

function SIM.boot(c)
  c.boots = c.boots + 1
  c.queue, c.timers, c.open, c.filter, c.alive = {}, {}, false, nil, true
  c.bootAt = SIM.now
  c.env = buildEnv(c)
  local fn = assert(load(c.files[norm(c.program)] or error("no program " .. c.program .. " on #" .. c.id),
    "@" .. c.program, "t", c.env))
  local args = c.args or {}
  c.co = coroutine.create(function() return fn(table.unpack(args)) end)
  c.queue[1] = table.pack("__start")
end

local function resume(c, ev)
  if not c.alive then return end
  if c.filter ~= nil and ev[1] ~= c.filter and ev[1] ~= "terminate" and ev[1] ~= "__start" then return end
  local ok, f = coroutine.resume(c.co, table.unpack(ev, 1, ev.n))
  if not ok then
    if f == REBOOT then
      if VERBOSE then print(("[%d] -- reboot --"):format(c.id)) end
      if c.nextProgram then c.program, c.args, c.nextProgram = c.nextProgram, nil, nil end
      SIM.boot(c)
    else
      print(("[%d] CRASH: %s"):format(c.id, tostring(f)))
      print(debug.traceback(c.co))
      c.alive, c.crashed = false, tostring(f)
    end
  elseif c.rebootPending then
    c.rebootPending = false
    if VERBOSE then print(("[%d] -- reboot --"):format(c.id)) end
    if c.nextProgram then c.program, c.args, c.nextProgram = c.nextProgram, nil, nil end
    SIM.boot(c)
  elseif coroutine.status(c.co) == "dead" then
    c.alive = false
    if VERBOSE then print(("[%d] program ended"):format(c.id)) end
  else
    c.filter = f
  end
end

-- Advance virtual time to `untilMs`, running every computer.
function SIM.runUntil(untilMs)
  local guard = 0
  while true do
    local progressed = false
    for _, c in pairs(SIM.computers) do
      while c.alive and #c.queue > 0 do
        local ev = table.remove(c.queue, 1)
        resume(c, ev)
        progressed = true
        guard = guard + 1
        if guard > 5e6 then error("event storm") end
      end
    end
    if not progressed then
      local nextT
      for _, c in pairs(SIM.computers) do
        if c.alive then for _, t in pairs(c.timers) do if not nextT or t < nextT then nextT = t end end end
      end
      if not nextT or nextT > untilMs then SIM.now = untilMs; return end
      local prevSec = math.floor(SIM.now / 1000)
      SIM.now = nextT
      if SIM.physics then
        for s = prevSec + 1, math.floor(SIM.now / 1000) do SIM.physics(s) end
      end
      for _, c in pairs(SIM.computers) do
        if c.alive then
          local due = {}
          for id, t in pairs(c.timers) do if t <= SIM.now then due[#due + 1] = id end end
          table.sort(due)
          for _, id in ipairs(due) do c.timers[id] = nil; c.queue[#c.queue + 1] = table.pack("timer", id) end
        end
      end
    end
  end
end

function SIM.run(seconds) SIM.runUntil(SIM.now + seconds * 1000) end

function SIM.mod(c, name) return c.env.package.loaded[name] end

return SIM
