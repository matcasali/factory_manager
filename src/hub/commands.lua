-- Hub command language, shared by the hub terminal, pocket remote, chat and touch.
--   modules                                  list everything
--   modules <target> on|off|toggle|status    target = master | group path | label | unique name
--   modules <group> on all                   also clear individual "off" switches below it
--   modules <target> priority <n>            load-shedding priority (lower = shed first)
--   modules <label> forget                   drop from the registry
--   groups                                   group tree with totals
--   groups <path>                            one group's totals (* = measured for the group)
--   rules | rules add <item> <low> <high> | rules del <item>
--   power | alerts | events | update | rollback | reboot <target> | floppy | secret
local util = require("lib.util")
local net = require("lib.net")
local R = require("hub.registry")
local CT = require("hub.control")

local CMD = {}
local H

function CMD.init(hub) H = hub end

-- Returns kind ("master"|"group"|"module"), path, list of modules; or nil, err.
local function resolve(target)
  if target == "master" or target == "all" then
    local all = {}
    for _, m in pairs(H.modules) do all[#all + 1] = m end
    return "master", "master", all
  end
  if H.modules[target] then return "module", target, { H.modules[target] } end
  local list = {}
  for label, m in pairs(H.modules) do
    if label:sub(1, #target + 1) == target .. "/" then list[#list + 1] = m end
  end
  if #list > 0 then return "group", target, list end
  for _, m in pairs(H.modules) do
    if m.name == target then list[#list + 1] = m end
  end
  if #list == 1 then return "module", list[1].label, list end
  if #list > 1 then return nil, "ambiguous name '" .. target .. "', use the full label" end
  return nil, "unknown module or group '" .. target .. "'"
end
CMD.resolve = resolve

local function sortByLabel(list) table.sort(list, function(a, b) return a.label < b.label end); return list end

local function line(m)
  local st = m.status or "?"
  local p = R.primary(m)
  local rate = p and m.rate[p] and (util.fmtRate(p, m.rate[p]) .. " " .. util.shortKey(p)) or ""
  -- "on" is the normal case, so only say why something is off
  local want = m.desired == nil and "?" or (m.desired and "" or ("off:" .. tostring(m.why)))
  local tail = (want ~= "" and (want .. " ") or "") .. rate
  return (("%-22s %-7s %s"):format(util.trunc(m.label, 22), st, tail):gsub("%s+$", ""))
end

local function cmdModules(args, src)
  local out = {}
  if not args[1] then
    local list = {}
    for _, m in pairs(H.modules) do list[#list + 1] = m end
    for _, m in ipairs(sortByLabel(list)) do out[#out + 1] = line(m) end
    if #out == 0 then out[1] = "no modules registered yet" end
    return out
  end
  local kind, path, list = resolve(args[1])
  if not kind then return { path } end
  local verb = args[2] or "status"
  if verb == "toggle" then verb = CT.switchOn(path) and "off" or "on" end
  if verb == "on" or verb == "off" then
    if verb == "on" and args[3] == "all" and kind ~= "module" then
      for _, m in ipairs(list) do H.switches[m.label] = nil end
      for k in pairs(H.switches) do
        if kind == "master" or k:sub(1, #path + 1) == path .. "/" then H.switches[k] = nil end
      end
    end
    CT.setSwitch(path, verb == "on")
    H.event("info", nil, ("%s %s %s by %s"):format(kind, path, verb:upper(), src.user or src.src or "?"))
    out[1] = ("%s %s switched %s (%d modules)"):format(kind, path, verb, #list)
    for _, m in ipairs(sortByLabel(list)) do
      if m.desired ~= (verb == "on") then out[#out + 1] = "  " .. m.label .. " stays " .. (m.desired and "on" or "off") .. " (" .. tostring(m.why) .. ")" end
    end
    return out
  elseif verb == "status" then
    for _, m in ipairs(sortByLabel(list)) do
      out[#out + 1] = line(m)
      for _, t in ipairs(R.alertTexts(m)) do out[#out + 1] = "    ! " .. t end
    end
    return out
  elseif verb == "priority" then
    local n = tonumber(args[3])
    if not n then return { "usage: modules <target> priority <number>" } end
    for _, m in ipairs(list) do m.prioOverride = n end
    H.dirty = true
    CT.recompute()
    return { ("priority of %d module(s) set to %d"):format(#list, n) }
  elseif verb == "forget" then
    if kind ~= "module" then return { "forget works on a single module" } end
    R.forget(path)
    return { "forgot " .. path }
  elseif verb == "reboot" then
    for _, m in ipairs(list) do if m.id then net.send(m.id, "REBOOT", {}) end end
    return { ("reboot sent to %d module(s)"):format(#list) }
  end
  return { "unknown action '" .. verb .. "'" }
end

local function ruleKey(s)
  if s:find("^%w+:[%w_%-%.]+:") then return s end -- already item:/fluid:/chem:
  return "item:" .. s
end

local function cmdRules(args, src)
  local sub = args[1]
  if not sub or sub == "list" then
    local out = {}
    for _, key in ipairs(util.sortedKeys(H.rules)) do
      local r = H.rules[key]
      local producers = 0
      for _, m in pairs(H.modules) do if m.produces and m.produces[key] then producers = producers + 1 end end
      out[#out + 1] = ("%-26s %s-%s  now %s  %s  (%d producers)"):format(util.trunc(util.shortKey(key), 26),
        util.fmt(r.low), util.fmt(r.high), util.fmt(r.amt), r.need == false and "HOLD" or "MAKE", producers)
    end
    if #out == 0 then out[1] = "no rules. e.g. rules add minecraft:iron_ingot 50k 100k" end
    return out
  elseif sub == "add" then
    local low, high = util.parseNum(args[3]), util.parseNum(args[4])
    if not args[2] or not low or not high or high <= low then return { "usage: rules add <item> <low> <high>" } end
    local key = ruleKey(args[2])
    H.rules[key] = { low = low, high = high }
    CT.saveRules()
    CT.rulesTick()
    CT.recompute()
    return { ("keep %s between %s and %s"):format(key, util.fmt(low), util.fmt(high)) }
  elseif sub == "del" then
    local key = args[2] and ruleKey(args[2])
    if not key or not H.rules[key] then return { "no such rule" } end
    H.rules[key] = nil
    CT.saveRules()
    CT.recompute()
    return { "deleted rule " .. key }
  end
  return { "usage: rules [list|add|del]" }
end

local function cmdPower()
  local p, s, me = H.power, H.shed, H.me
  local out = {}
  if p.max then
    out[#out + 1] = ("stored %s / %s FE (%d%%)  trend %s FE/t  %s"):format(util.fmt(p.e), util.fmt(p.max),
      math.floor(p.frac * 100), util.fmt(p.rate or 0),
      p.eta and ((p.rate < 0 and "empty in " or "full in ") .. util.fmtDur(p.eta)) or "")
  else
    out[#out + 1] = "no power data (no online modules in group '" .. tostring(H.cfg.power.group) .. "')"
  end
  out[#out + 1] = s.cutoff and ("shedding: level %d, priority <= %d off"):format(s.level, s.cutoff) or "shedding: none"
  if me.energy then out[#out + 1] = ("ME energy %s / %s FE"):format(util.fmt(me.energy), util.fmt(me.energy_max or 0)) end
  if me.usage then out[#out + 1] = ("ME use %s FE/t"):format(util.fmt(me.usage)) end
  return out
end

local function cmdAlerts()
  local out = {}
  local list = {}
  for _, m in pairs(H.modules) do list[#list + 1] = m end
  for _, m in ipairs(sortByLabel(list)) do
    for _, t in ipairs(R.alertTexts(m)) do out[#out + 1] = m.label .. ": " .. t end
  end
  if #out == 0 then out[1] = "no active alerts" end
  return out
end

local function groupSummary(nd)
  local parts = { ("%d/%d run"):format(nd.run, nd.n) }
  if nd.bad > 0 then parts[#parts + 1] = nd.bad .. " fault" end
  if nd.warn > 0 then parts[#parts + 1] = nd.warn .. " warn" end
  if nd.rate["fe:out"] then parts[#parts + 1] = util.fmtRate("fe:out", nd.rate["fe:out"]) end
  if nd.prim and not nd.prim:find("^fe:") then
    parts[#parts + 1] = util.fmtRate(nd.prim, nd.rate[nd.prim]) .. " " .. util.shortKey(nd.prim)
  end
  return table.concat(parts, "  ")
end

local function cmdGroups(args)
  local nodes = R.groupTree(util.now())
  local out = {}
  if args[1] then
    local nd = nodes[args[1]]
    if not nd then return { "no group '" .. args[1] .. "'" } end
    out[1] = nd.path .. "  " .. groupSummary(nd)
    for _, k in ipairs(util.sortedKeys(nd.hour, function(a, b) return nd.hour[a] > nd.hour[b] end)) do
      out[#out + 1] = ("  %s%s  %s  (hour %s)"):format(nd.own[k] and "* " or "", util.shortKey(k),
        util.fmtRate(k, nd.rate[k]), util.fmt(nd.hour[k]))
    end
    for _, k in ipairs(util.sortedKeys(nd.gauges)) do
      out[#out + 1] = ("  * %s = %s"):format(k, util.fmt(nd.gauges[k], 2))
    end
    for _, kp in ipairs(nd.kids) do out[#out + 1] = "  group " .. kp end
    for _, l in ipairs(nd.mods) do out[#out + 1] = "  " .. l .. "  " .. (H.modules[l].status or "?") end
    return out
  end
  local function walk(path)
    local nd = nodes[path]
    out[#out + 1] = ("  "):rep(nd.depth) .. path:match("[^/]+$") .. "  " .. groupSummary(nd)
    for _, kp in ipairs(nd.kids) do walk(kp) end
  end
  for _, path in ipairs(util.sortedKeys(nodes)) do
    if not nodes[path].parent then walk(path) end
  end
  if #out == 0 then out[1] = "no groups (label computers like mob/blaze to make one)" end
  return out
end

local function cmdEvents()
  local out = {}
  for i = math.max(1, #H.events - 15), #H.events do
    local e = H.events[i]
    out[#out + 1] = os.date("%H:%M", e.t / 1000) .. " " .. (e.label and (e.label .. ": ") or "") .. e.text
  end
  return out
end

local HELP = {
  "modules [<target> on|off|toggle|status|priority <n>|forget|reboot]",
  "  target: master | group (metals) | label (metals/smelter) | name",
  "groups [<path>] (tree with totals; * = measured for the group)",
  "rules [list | add <item> <low> <high> | del <item>]",
  "power | alerts | events",
  "update (pull code from GitHub) | rollback | reboot <target>",
  "floppy (write installer disk) | secret (hub terminal only)",
}

function CMD.exec(lineStr, src)
  src = src or {}
  local args = util.words(lineStr or "")
  local cmd = table.remove(args, 1)
  if not cmd then return {} end
  cmd = cmd:lower()
  local ok, res = pcall(function()
    if cmd == "modules" or cmd == "m" then return cmdModules(args, src)
    elseif cmd == "rules" then return cmdRules(args, src)
    elseif cmd == "groups" or cmd == "g" then return cmdGroups(args)
    elseif cmd == "power" then return cmdPower()
    elseif cmd == "alerts" then return cmdAlerts()
    elseif cmd == "events" then return cmdEvents()
    elseif cmd == "reboot" then return cmdModules({ args[1] or "", "reboot" }, src)
    elseif cmd == "update" then return H.code.update()
    elseif cmd == "rollback" then return H.code.rollback()
    elseif cmd == "floppy" then return H.code.floppy()
    elseif cmd == "secret" then
      if src.src ~= "terminal" then return { "secret is only shown on the hub terminal" } end
      return { "network secret: " .. H.secret }
    elseif cmd == "help" or cmd == "?" then return HELP
    end
    return { "unknown command '" .. cmd .. "' - try help" }
  end)
  if not ok then util.err("command", lineStr, res); return { "error: " .. tostring(res) } end
  return res
end

return CMD
