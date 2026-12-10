-- Atomic-ish saves for CC:Tweaked. fs.move cannot overwrite, so a save is:
--   write path.tmp -> move path to path.bak -> move path.tmp to path -> delete path.bak
-- A crash at any point leaves at least one complete copy; load() tries path, .tmp, .bak.

local M = {}

local SER = { compact = true, allow_repetitions = true }

local function readAll(path)
  local h = fs.open(path, "rb")
  if not h then return nil end
  local s = h.readAll()
  h.close()
  return s
end

local function parse(s)
  if not s or s == "" then return nil end
  local ok, v = pcall(textutils.unserialize, s)
  if ok then return v end
end

function M.serialize(value) return textutils.serialize(value, SER) end

-- Save a Lua value. Returns true or false, err (e.g. disk full).
function M.save(path, value)
  local ok, data = pcall(textutils.serialize, value, SER)
  if not ok then return false, "serialize: " .. tostring(data) end
  return M.saveRaw(path, data)
end

function M.saveRaw(path, data)
  local dir = fs.getDir(path)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local tmp, bak = path .. ".tmp", path .. ".bak"
  local ok, err = pcall(function()
    if fs.exists(tmp) then fs.delete(tmp) end
    local h = assert(fs.open(tmp, "wb"))
    h.write(data)
    h.close()
    if fs.exists(path) then
      if fs.exists(bak) then fs.delete(bak) end
      fs.move(path, bak)
    end
    fs.move(tmp, path)
    if fs.exists(bak) then fs.delete(bak) end
  end)
  if not ok then return false, tostring(err) end
  return true
end

-- Load a value saved with save(). Returns default if nothing valid exists.
function M.load(path, default)
  for _, p in ipairs({ path, path .. ".tmp", path .. ".bak" }) do
    if fs.exists(p) then
      local v = parse(readAll(p))
      if v ~= nil then return v end
    end
  end
  return default
end

function M.readFile(path) return readAll(path) end

function M.writeFile(path, data)
  local dir = fs.getDir(path)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local h = fs.open(path, "wb")
  if not h then return false end
  h.write(data)
  h.close()
  return true
end

return M
