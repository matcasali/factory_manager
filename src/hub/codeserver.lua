-- Code and profile server.
-- * Hashes /fm/code and builds a manifest per role; netboot loaders fetch the
--   signed manifest, then download changed files (content-addressed, unsigned).
-- * `update` pulls the tree from GitHub into /fm/stage, swaps it in, and reboots
--   agents and views so they fetch the new version.
-- * `floppy` writes an installer disk.
local util = require("lib.util")
local store = require("lib.store")
local net = require("lib.net")
local sha = require("lib.sha256")

local CS = {}
local CODE, STAGE, OLD = "/fm/code", "/fm/stage", "/fm/code.old"
local H

CS.ROLES = {
  agent = { "lib/", "agent/", "drivers/", "profiles/", "boot/" },
  view = { "lib/", "views/", "boot/" },
}

local hashes = {}   -- relative path -> sha256 hex
CS.manifests = {}   -- role -> { version, files = { path = hash } }

local function walk(dir, rel, out)
  for _, name in ipairs(fs.list(dir)) do
    local full, r = fs.combine(dir, name), rel == "" and name or (rel .. "/" .. name)
    if fs.isDir(full) then walk(full, r, out)
    elseif name:sub(1, 1) ~= "." then out[#out + 1] = r end
  end
  return out
end

function CS.init(hub) H = hub end

-- Hash every file (yielding between files so other computers keep running).
function CS.scan()
  hashes = {}
  for _, r in ipairs(walk(CODE, "", {})) do
    hashes[r] = sha.hex(store.readFile(fs.combine(CODE, r)) or "")
    sleep(0)
  end
  for role, prefixes in pairs(CS.ROLES) do
    local files, lines = {}, {}
    for _, path in ipairs(util.sortedKeys(hashes)) do
      for _, p in ipairs(prefixes) do
        if path:sub(1, #p) == p then
          files[path] = hashes[path]
          lines[#lines + 1] = path .. "=" .. hashes[path]
          break
        end
      end
    end
    CS.manifests[role] = { version = sha.hex(table.concat(lines, "\n")):sub(1, 16), files = files }
  end
  util.info(("code scanned: %d files, agent %s, view %s"):format(util.count(hashes),
    CS.manifests.agent.version, CS.manifests.view.version))
end

function CS.version(role) return CS.manifests[role] and CS.manifests[role].version end

-- CODE_REQ (signed) -> CODE_MANIFEST (signed)
function CS.handleRequest(msg)
  local role = msg.b.role and msg.b.role:match("^(%w+)") or "agent"
  local man = CS.manifests[role]
  if not man then return end
  net.send(msg.f, "CODE_MANIFEST", { role = "hub", version = man.version, files = man.files, rid = msg.b.rid })
end

-- Unsigned file requests: serve only paths that are in a manifest, with a matching hash.
function CS.handleFile(sender, req)
  if type(req) ~= "table" or req.op ~= "get" or type(req.path) ~= "string" then return end
  local h = hashes[req.path]
  if not h or h ~= req.hash then return end
  local data = store.readFile(fs.combine(CODE, req.path))
  if data then net.sendRaw(sender, { op = "file", path = req.path, data = data }) end
end

---------------------------------------------------------------- GitHub update

local function httpGet(url, binary)
  local headers = { ["User-Agent"] = "cc-factory-hub" }
  local tok = H.cfg.github and H.cfg.github.token
  if tok then headers.Authorization = "Bearer " .. tok end
  local h, err, resp = http.get({ url = url, headers = headers, binary = binary })
  if not h then
    if resp then resp.close() end
    return nil, err
  end
  local s = h.readAll()
  h.close()
  return s
end

local function json(url)
  local s, err = httpGet(url)
  if not s then return nil, err end
  local ok, v = pcall(textutils.unserializeJSON, s)
  if not ok or not v then return nil, "bad JSON from " .. url end
  return v
end

-- Download the repository's code tree into STAGE. Returns commit sha or nil, err.
function CS.fetch(log)
  local gh = H.cfg.github
  if not gh or not gh.repo or gh.repo:find("your%-name") then return nil, "set github.repo in /fm/hub_settings.lua" end
  if not http then return nil, "HTTP API disabled" end
  local commit, err = json(("https://api.github.com/repos/%s/commits/%s"):format(gh.repo, gh.branch or "main"))
  if not commit then return nil, err end
  local shaRef = commit.sha
  local tree
  tree, err = json(("https://api.github.com/repos/%s/git/trees/%s?recursive=1"):format(gh.repo, shaRef))
  if not tree then return nil, err end
  if tree.truncated then return nil, "repository tree too large for one API call" end
  local prefix = gh.path or ""
  if fs.exists(STAGE) then fs.delete(STAGE) end
  local n = 0
  for _, e in ipairs(tree.tree or {}) do
    if e.type == "blob" and e.path:sub(1, #prefix) == prefix then
      local rel = e.path:sub(#prefix + 1)
      local raw = ("https://raw.githubusercontent.com/%s/%s/%s"):format(gh.repo, shaRef, e.path)
      local data, derr = httpGet(raw, true)
      if not data then return nil, rel .. ": " .. tostring(derr) end
      store.writeFile(fs.combine(STAGE, rel), data)
      n = n + 1
      if log then log(("  %s (%d bytes)"):format(rel, #data)) end
    end
  end
  if n == 0 then return nil, "no files under '" .. prefix .. "' in " .. gh.repo end
  store.writeFile(fs.combine(STAGE, ".commit"), shaRef)
  return shaRef, n
end

local function swapIn()
  if fs.exists(OLD) then fs.delete(OLD) end
  fs.move(CODE, OLD)
  fs.move(STAGE, CODE)
end

local function afterSwap(oldAgent, oldView, oldHubFiles)
  CS.scan()
  local out = {}
  local agentChanged = CS.version("agent") ~= oldAgent
  local viewChanged = CS.version("view") ~= oldView
  local n = 0
  for _, m in pairs(H.modules) do
    if agentChanged and m.id and m.status ~= "offline" then net.send(m.id, "REBOOT", {}); n = n + 1 end
  end
  if viewChanged then for id in pairs(H.subs) do net.send(id, "REBOOT", {}) end end
  out[#out + 1] = ("agents: %s (%d rebooting)"):format(agentChanged and "new version" or "unchanged", n)
  out[#out + 1] = "views: " .. (viewChanged and "new version, rebooting" or "unchanged")
  if oldHubFiles ~= CS.hubFingerprint() then
    out[#out + 1] = "hub code changed: rebooting hub in 3 s"
    H.later(3, os.reboot)
  end
  return out
end

function CS.hubFingerprint()
  local lines = {}
  for _, p in ipairs(util.sortedKeys(hashes)) do
    if p:sub(1, 4) == "hub/" or p:sub(1, 4) == "lib/" then lines[#lines + 1] = p .. hashes[p] end
  end
  return table.concat(lines)
end

function CS.update()
  util.info("update: fetching from GitHub")
  local oldA, oldV, oldH = CS.version("agent"), CS.version("view"), CS.hubFingerprint()
  local ref, n = CS.fetch(function(s) util.info(s) end)
  if not ref then return { "update failed: " .. tostring(n) } end
  swapIn()
  local out = { ("fetched %d files at %s"):format(n, ref:sub(1, 8)) }
  for _, l in ipairs(afterSwap(oldA, oldV, oldH)) do out[#out + 1] = l end
  return out
end

function CS.rollback()
  if not fs.exists(OLD) then return { "nothing to roll back to" } end
  local oldA, oldV, oldH = CS.version("agent"), CS.version("view"), CS.hubFingerprint()
  if fs.exists(STAGE) then fs.delete(STAGE) end
  fs.move(OLD, STAGE)
  swapIn()
  local out = { "rolled back to the previous code" }
  for _, l in ipairs(afterSwap(oldA, oldV, oldH)) do out[#out + 1] = l end
  return out
end

---------------------------------------------------------------- installer floppy

function CS.floppy()
  local drive = util.findName(function(n)
    return peripheral.hasType(n, "drive") and util.get(n, "hasData") == true
  end)
  if not drive then return { "attach a disk drive with a floppy to the hub" } end
  local mount = util.get(drive, "getMountPath")
  if not mount then return { "cannot mount the floppy" } end
  local files = {
    ["install.lua"] = "boot/install.lua",
    ["fm/boot/startup.lua"] = "boot/startup.lua",
    ["fm/boot/sha256.lua"] = "lib/sha256.lua",
    ["fm/boot/net.lua"] = "lib/net.lua",
  }
  for dst, src in pairs(files) do
    local data = store.readFile(fs.combine(CODE, src))
    if not data then return { "missing " .. src .. " in /fm/code" } end
    store.writeFile(fs.combine(mount, dst), data)
  end
  store.writeFile(fs.combine(mount, "fm/secret"), H.secret)
  store.writeFile(fs.combine(mount, "fm/hub"), tostring(os.getComputerID()))
  pcall(peripheral.call, drive, "setDiskLabel", "factory installer")
  return { "installer written to " .. mount .. ". On a new computer: label it, insert, run",
    "  " .. mount .. "/install agent      (or: install view dashboard)",
    "A pocket computer in the drive gets it directly: take it out, run  install view pocket",
    "The floppy holds the network secret: keep it out of other players' hands." }
end

return CS
