-- Network client for views: subscribes to the hub, keeps the latest snapshot in
-- client.model / client.hist, and runs commands.
-- Events raised for the view's UI loop:
--   "fm_model"            new snapshot (read client.model)
--   "fm_event", event     hub event { t, kind, label, text } (faults, recoveries, info)
local util = require("lib.util")
local store = require("lib.store")
local net = require("lib.net")

local Client = {}

function Client.connect(kind)
  local cfg = store.load("/fm/config")
  if not cfg or not cfg.secret then error("no /fm/config with a secret - run the installer", 0) end
  net.init(cfg.secret)
  local modem, err = net.openModem(cfg.modem)
  if not modem then error(err, 0) end

  local c = { model = nil, hist = {}, ghist = {}, connected = false, hub = cfg.hub, kind = kind, lastState = 0 }
  local results = {}
  local codeVersion = store.readFile("/fm/code/.version")

  local function sub()
    if c.hub then net.send(c.hub, "SUB", { kind = kind }) else net.broadcast("SUB", { kind = kind }) end
  end

  local function handle(msg)
    local b = msg.b
    if msg.t == "WELCOME" and b.role == "hub" then
      if c.hub ~= msg.f then
        c.hub = msg.f
        cfg.hub = msg.f
        store.save("/fm/config", cfg)
      end
      if b.code and codeVersion and b.code ~= codeVersion then
        sleep(math.random() * 5)
        os.reboot()
      end
      return
    end
    if msg.f ~= c.hub then return end
    if msg.t == "STATE" then
      c.model, c.connected, c.lastState = b, true, util.now()
      os.queueEvent("fm_model")
    elseif msg.t == "HIST" then
      c.hist, c.ghist = b.series or {}, b.groups or {}
      os.queueEvent("fm_model")
    elseif msg.t == "EVENT" then
      os.queueEvent("fm_event", b)
    elseif msg.t == "RESULT" and b.rid then
      results[b.rid] = b.lines or {}
      os.queueEvent("fm_result", b.rid)
    elseif msg.t == "REBOOT" then
      sleep(math.random() * 5)
      os.reboot()
    end
  end

  -- Run in parallel with the view's UI loop.
  function c.loop()
    sub()
    local subTimer = os.startTimer(c.hub and 60 or 5)
    while true do
      local ev, a, b2, c2 = os.pullEvent()
      if ev == "rednet_message" then
        local msg = net.fromEvent(a, b2, c2)
        if msg then
          local ok, e = pcall(handle, msg)
          if not ok then util.err("client:", e) end
        end
      elseif ev == "timer" and a == subTimer then
        if c.connected and util.now() - c.lastState > 30000 then
          c.connected = false
          os.queueEvent("fm_model")
        end
        sub()
        subTimer = os.startTimer(c.connected and 60 or 5)
      end
    end
  end

  -- Run a hub command; returns a list of output lines.
  function c.command(line, user)
    if not c.hub then return { "hub not found yet" } end
    local rid = ("%d-%d"):format(os.getComputerID(), math.random(1, 2 ^ 30))
    net.send(c.hub, "CMD", { line = line, rid = rid, user = user })
    local timer = os.startTimer(8)
    while true do
      local ev, a = os.pullEvent()
      if ev == "fm_result" and a == rid then
        os.cancelTimer(timer)
        local r = results[rid]
        results[rid] = nil
        return r
      elseif ev == "timer" and a == timer then
        return { "no answer from hub" }
      end
    end
  end

  return c
end

-- Boilerplate for a view module: run standalone with a network client.
function Client.runView(view, kind)
  local c = Client.connect(kind)
  parallel.waitForAny(c.loop, function() view.run(c) end)
end

return Client
