-- Installer.
--   From the hub's installer floppy (has the secret):
--     disk/install agent
--     disk/install view dashboard|pocket|chatbox|signs|hud
--   Pocket computers: put the pocket itself in the hub's disk drive, run `floppy` on the
--   hub, take it out and run:  install view pocket
--   From GitHub (one line, asks for the secret; the hub shows it with `secret`):
--     wget run https://raw.githubusercontent.com/<owner>/<repo>/main/src/boot/install.lua agent <owner>/<repo> [branch]
--   Hub (downloads the whole code tree from GitHub):
--     wget run https://raw.githubusercontent.com/<owner>/<repo>/main/src/boot/install.lua hub <owner>/<repo> [branch]
local args = { ... }
local role = args[1]

local function usage()
  print("usage: install agent [owner/repo [branch]]")
  print("       install view <dashboard|pocket|chatbox|signs|hud> [owner/repo [branch]]")
  print("       install hub <owner/repo> [branch]")
end

local function readFile(p)
  local h = fs.open(p, "rb"); if not h then return nil end
  local s = h.readAll(); h.close(); return s
end
local function writeFile(p, s)
  local d = fs.getDir(p)
  if d ~= "" and not fs.exists(d) then fs.makeDir(d) end
  local h = assert(fs.open(p, "wb")); h.write(s); h.close()
end
local function httpGet(url)
  local h, err = http.get({ url = url, headers = { ["User-Agent"] = "cc-factory-installer" }, binary = true })
  if not h then error("download failed: " .. url .. " (" .. tostring(err) .. ")", 0) end
  local s = h.readAll(); h.close(); return s
end

if role ~= "agent" and role ~= "view" and role ~= "hub" then usage(); return end
local fullRole = role
local rest = 2
if role == "view" then
  if not args[2] then usage(); return end
  fullRole = "view:" .. args[2]
  rest = 3
end
local repo, branch = args[rest], args[rest + 1] or "main"

if not os.getComputerLabel() and role == "agent" then
  print("Label this computer first, e.g.: label set metals/ore_processing")
  return
end

if role == "hub" then
  if not repo then usage(); return end
  print("Downloading code from " .. repo .. "@" .. branch)
  local commit = textutils.unserializeJSON(httpGet(("https://api.github.com/repos/%s/commits/%s"):format(repo, branch)))
  local tree = textutils.unserializeJSON(httpGet(("https://api.github.com/repos/%s/git/trees/%s?recursive=1"):format(repo, commit.sha)))
  if fs.exists("/fm/code") then fs.delete("/fm/code") end
  local n = 0
  for _, e in ipairs(tree.tree) do
    if e.type == "blob" and e.path:sub(1, 4) == "src/" then
      writeFile("/fm/code/" .. e.path:sub(5), httpGet(("https://raw.githubusercontent.com/%s/%s/%s"):format(repo, commit.sha, e.path)))
      n = n + 1
      write(".")
    end
  end
  print()
  print(n .. " files installed")
  if not fs.exists("/fm/hub_settings.lua") then
    local s = readFile("/fm/code/hub/settings_default.lua")
    s = s:gsub('repo = "your%-name/your%-repo"', 'repo = "' .. repo .. '"'):gsub('branch = "main"', 'branch = "' .. branch .. '"')
    writeFile("/fm/hub_settings.lua", s)
  end
  writeFile("/startup.lua", [[
-- factory hub
while true do
  shell.run("/fm/code/hub/main.lua")
  print("hub stopped; restarting in 10 s (Ctrl+T to stay in the shell)")
  sleep(10)
end
]])
  print("Done. Edit /fm/hub_settings.lua if needed, then reboot.")
  return
end

-- agent / view
local here = fs.getDir(shell.getRunningProgram())
local fromDisk = fs.exists(fs.combine(here, "fm/boot/startup.lua"))
local files = { ["/startup.lua"] = "fm/boot/startup.lua", ["/fm/boot/sha256.lua"] = "fm/boot/sha256.lua",
  ["/fm/boot/net.lua"] = "fm/boot/net.lua" }
local secret, hub
if fromDisk then
  for dst, src in pairs(files) do writeFile(dst, readFile(fs.combine(here, src))) end
  secret = readFile(fs.combine(here, "fm/secret"))
  hub = tonumber(readFile(fs.combine(here, "fm/hub")) or "")
else
  if not repo then print("Not on an installer floppy: give owner/repo to download from GitHub."); usage(); return end
  local base = ("https://raw.githubusercontent.com/%s/%s/src/"):format(repo, branch)
  writeFile("/startup.lua", httpGet(base .. "boot/startup.lua"))
  writeFile("/fm/boot/sha256.lua", httpGet(base .. "lib/sha256.lua"))
  writeFile("/fm/boot/net.lua", httpGet(base .. "lib/net.lua"))
  write("Network secret (hub command `secret`): ")
  secret = read("*")
end
if not secret or #secret < 16 then print("missing or too short secret"); return end

local old = fs.exists("/fm/config") and textutils.unserialize(readFile("/fm/config")) or {}
old.secret, old.role, old.hub = secret, fullRole, hub or old.hub
writeFile("/fm/config", textutils.serialize(old))

-- Written onto this computer directly (a pocket or computer placed in the hub's disk drive
-- while running `floppy`): drop the installer copy and the floppy's label.
if fromDisk and here == "" then
  for _, p in ipairs({ "/install.lua", "/fm/secret", "/fm/hub" }) do if fs.exists(p) then fs.delete(p) end end
  if os.getComputerLabel() == "factory installer" then os.setComputerLabel(nil) end
end
print("Installed as " .. fullRole .. ". Rebooting...")
sleep(1)
os.reboot()
