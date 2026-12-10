-- Signed, versioned messages over rednet (ender modems).
--
-- Wire format (rednet protocol "fmnet"):
--   { fm = VERSION, d = <serialized inner table>, m = HMAC-SHA256(secret, d) }
--   inner = { v = VERSION, t = "TYPE", f = senderId, to = targetId|nil, s = seq, b = body }
-- The MAC covers the exact serialized string, so no canonical encoding is needed,
-- and nothing is deserialized before the MAC checks out.
--
-- Replay protection: seq is os.epoch("utc") in ms, forced strictly increasing per
-- sender. Receivers drop anything not newer than the last seq seen from that
-- sender, and anything more than WINDOW ms away from their own clock (all
-- computers on a server share the same wall clock). No disk state is needed:
-- after a reboot, old captures are already outside the window.
--
-- File transfer (protocol "fmnet.file") is unsigned: files are content-addressed
-- and checked against the SHA-256 list in a signed manifest.

local base = (...) or "lib.net"
local sha = require((base:gsub("net$", "sha256")))

local M = {
  PROTOCOL = "fmnet",
  FILE_PROTOCOL = "fmnet.file",
  VERSION = 1,
  WINDOW = 120000,
  MAX = 262144,
}
M.stats = { sent = 0, recv = 0, rejected = 0, lastReject = nil }

local key
local myId = os.getComputerID()
local lastSeq = 0
local seen = {}                                   -- [senderId] = last accepted seq
local cache = setmetatable({}, { __mode = "k" })  -- env table -> decoded msg (parallel coroutines share event tables)

local SER = { compact = true, allow_repetitions = true }

function M.init(secret)
  assert(type(secret) == "string" and #secret >= 16, "network secret missing or too short")
  key = sha.hmacKey(secret)
end

function M.id() return myId end

-- Open the first wireless modem (ender modems report isWireless() = true).
function M.openModem(preferred)
  local name
  if preferred and peripheral.isPresent(preferred) then
    name = preferred
  else
    for _, n in ipairs(peripheral.getNames()) do
      if peripheral.hasType(n, "modem") then
        local ok, wl = pcall(peripheral.call, n, "isWireless")
        if ok and wl then name = n; break end
      end
    end
  end
  if not name then return nil, "no ender/wireless modem attached" end
  rednet.open(name)
  return name
end

local function nextSeq()
  local now = os.epoch("utc")
  if now <= lastSeq then now = lastSeq + 1 end
  lastSeq = now
  return now
end

-- Build a signed envelope. `to` may be nil for messages meant for several receivers.
function M.pack(t, body, to)
  local data = textutils.serialize({ v = M.VERSION, t = t, f = myId, to = to, s = nextSeq(), b = body or {} }, SER)
  return { fm = M.VERSION, d = data, m = sha.hmac(key, data) }
end

function M.sendEnv(to, env)
  M.stats.sent = M.stats.sent + 1
  return rednet.send(to, env, M.PROTOCOL)
end

function M.send(to, t, body) return M.sendEnv(to, M.pack(t, body, to)) end

function M.broadcast(t, body)
  M.stats.sent = M.stats.sent + 1
  rednet.broadcast(M.pack(t, body, nil), M.PROTOCOL)
end

local function reject(why)
  M.stats.rejected = M.stats.rejected + 1
  M.stats.lastReject = why
  return nil, why
end

-- Verify and decode an envelope received from rednet sender `sender`.
-- Returns msg = { t, f, to, s, b } or nil, reason.
function M.unpack(sender, env)
  if type(env) ~= "table" then return reject("format") end
  local hit = cache[env]
  if hit then return hit end
  if env.fm ~= M.VERSION then return reject("version " .. tostring(env.fm)) end
  if type(env.d) ~= "string" or type(env.m) ~= "string" then return reject("format") end
  if #env.d > M.MAX then return reject("size") end
  if sha.hmac(key, env.d) ~= env.m then return reject("bad mac from " .. tostring(sender)) end
  local ok, msg = pcall(textutils.unserialize, env.d)
  if not ok or type(msg) ~= "table" or type(msg.b) ~= "table" then return reject("parse") end
  if msg.v ~= M.VERSION then return reject("inner version") end
  if msg.to ~= nil and msg.to ~= myId then return nil, "not for us" end
  if msg.f ~= sender then return reject("sender mismatch") end
  local now = os.epoch("utc")
  if type(msg.s) ~= "number" or math.abs(msg.s - now) > M.WINDOW then return reject("stale") end
  local last = seen[msg.f]
  if last and msg.s <= last then return reject("replay") end
  seen[msg.f] = msg.s
  M.stats.recv = M.stats.recv + 1
  cache[env] = msg
  return msg
end

-- Decode a rednet_message event's arguments if it is ours. Returns msg or nil.
function M.fromEvent(sender, env, protocol)
  if protocol ~= M.PROTOCOL then return nil end
  return (M.unpack(sender, env))
end

-- Send (or broadcast when to == nil) and wait for a reply of type replyType.
-- If body.rid is set, the reply must echo it. Only used where nothing else in
-- the same coroutine needs events meanwhile.
function M.request(to, t, body, replyType, timeout)
  if to then M.send(to, t, body) else M.broadcast(t, body) end
  local timer = os.startTimer(timeout or 5)
  while true do
    local ev, a, b, c = os.pullEvent()
    if ev == "timer" and a == timer then return nil, "timeout" end
    if ev == "rednet_message" then
      local msg = M.fromEvent(a, b, c)
      if msg and msg.t == replyType and (to == nil or msg.f == to)
        and (body == nil or body.rid == nil or msg.b.rid == body.rid) then
        os.cancelTimer(timer)
        return msg
      end
    end
  end
end

---------------------------------------------------------------- raw files

function M.sendRaw(to, tbl) rednet.send(to, tbl, M.FILE_PROTOCOL) end

-- Request one file by path and expected hash; verifies the content hash.
function M.fetchFile(hub, path, hash, timeout)
  for _ = 1, 3 do
    rednet.send(hub, { op = "get", path = path, hash = hash }, M.FILE_PROTOCOL)
    local timer = os.startTimer(timeout or 6)
    while true do
      local ev, a, b, c = os.pullEvent()
      if ev == "timer" and a == timer then break end
      if ev == "rednet_message" and a == hub and c == M.FILE_PROTOCOL and type(b) == "table"
        and b.op == "file" and b.path == path and type(b.data) == "string" then
        os.cancelTimer(timer)
        if sha.hex(b.data) == hash then return b.data end
        return nil, "hash mismatch for " .. path
      end
    end
  end
  return nil, "timeout fetching " .. path
end

return M
