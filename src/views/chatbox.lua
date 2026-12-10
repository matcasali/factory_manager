-- Chat Box view: one toast per new fault / recovery, and chat commands.
--   $fm modules metals off      (prefix configurable)
-- Only players listed in settings may run commands or receive toasts.
--
-- Settings (/fm/view_settings.lua -> chatbox = { ... }):
--   players = { "YourName" }         toast recipients and allowed command users
--   prefix  = "$fm"                  AP hides "$"-prefixed messages from other players
--                                    (UNVERIFIED: check that your message disappears
--                                    from chat for a second player before relying on it)
--   kinds   = { fault = true, recover = true, warn = false, info = false }
--
-- API assumptions (AP 0.8.1a): sendToast(message, title, username) and, if present,
-- sendMessageToPlayer(message, username). Both may return nil, err while the chat
-- box is on cooldown, so messages go through a retrying queue.
package.path = "/fm/code/?.lua;/fm/code/?/init.lua;" .. package.path
local util = require("lib.util")

local V = {}

local DEFAULTS = { players = {}, prefix = "$fm", kinds = { fault = true, recover = true }, spacing = 1.2, title = "Factories" }

local function settings()
  local ok, s = pcall(dofile, "/fm/view_settings.lua")
  local cfg = util.merge(DEFAULTS, ok and type(s) == "table" and s.chatbox or {})
  cfg.allowed = {}
  for _, p in ipairs(cfg.players) do cfg.allowed[p:lower()] = true end
  return cfg
end

local function findBox()
  return util.findName(function(n) return util.typeMatches(n, "chat_?box") end)
end

function V.run(client)
  local cfg = settings()
  local queue = {}

  local function push(kind, player, text, title)
    queue[#queue + 1] = { kind = kind, player = player, text = text, title = title, tries = 0 }
    os.queueEvent("fm_chat")
  end

  local function sendOne(box, q)
    if q.kind == "toast" then
      return util.call(box, "sendToast", q.text, q.title or cfg.title, q.player)
    end
    if util.hasMethod(box, "sendMessageToPlayer") then
      return util.call(box, "sendMessageToPlayer", q.text, q.player, cfg.title)
    end
    return util.call(box, "sendToast", q.text, cfg.title, q.player)
  end

  local function sender()
    while true do
      if #queue == 0 then os.pullEvent("fm_chat") end
      local box = findBox()
      local q = queue[1]
      if q and box then
        local ok, res = sendOne(box, q)
        if ok and res ~= nil and res ~= false then
          table.remove(queue, 1)
        else
          q.tries = q.tries + 1
          if q.tries > 5 then table.remove(queue, 1); util.warn("chat send failed:", tostring(res)) end
        end
        sleep(cfg.spacing)
      elseif q and not box then
        sleep(10)
      end
    end
  end

  local function events()
    while true do
      local ev, a, b, c, d = os.pullEvent()
      if ev == "fm_event" and type(a) == "table" and cfg.kinds[a.kind] then
        local title = a.kind == "recover" and "Recovered" or a.kind == "fault" and "Factory fault" or "Factories"
        local text = (a.label and (a.label .. ": ") or "") .. tostring(a.text)
        for _, p in ipairs(cfg.players) do push("toast", p, text, title) end
      elseif ev == "chat" then
        -- chat: username, message, uuid, isHidden
        local user, msg = a, b
        if type(msg) == "string" then
          local rest = msg:match("^%s*" .. cfg.prefix:gsub("%p", "%%%0") .. "%s+(.+)$")
          if rest and cfg.allowed[tostring(user):lower()] then
            local lines = client.command(rest, user)
            for i = 1, math.min(#lines, 8) do push("msg", user, lines[i]) end
            if #lines > 8 then push("msg", user, ("... %d more lines (use the hub terminal)"):format(#lines - 8)) end
          elseif rest then
            push("msg", user, "not allowed")
          end
        end
      end
    end
  end

  if not findBox() then util.warn("chatbox: no Chat Box attached yet") end
  parallel.waitForAny(sender, events)
end

if (...) ~= "views.chatbox" then require("lib.client").runView(V, "chatbox") end
return V
