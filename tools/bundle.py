"""Pack src/ into one self-extracting Lua program, dist/fm_bundle.lua.

Drag it onto the hub computer (run `import` first), then run `fm_bundle`.
Re-dropping a newer bundle and running it again is an update: the hub restarts,
and agents and views fetch the new code from it.

Usage: python tools/bundle.py
"""
import hashlib
import pathlib
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "src"
OUT = ROOT / "dist" / "fm_bundle.lua"


def long_string(text: str) -> str:
    level = 0
    while f"]{'=' * level}]" in text:
        level += 1
    eq = "=" * level
    # Lua drops a newline right after the opening bracket, so add one to keep the text exact.
    return f"[{eq}[\n{text}]{eq}]"


def main() -> None:
    files = sorted(p for p in SRC.rglob("*") if p.is_file())
    entries, digest = [], hashlib.sha256()
    for p in files:
        rel = p.relative_to(SRC).as_posix()
        text = p.read_bytes().decode("utf-8").replace("\r\n", "\n")
        if any(ord(c) > 127 for c in text):
            raise SystemExit(f"{rel}: non-ASCII characters (CC files should be ASCII)")
        digest.update(rel.encode() + text.encode())
        entries.append(f"  [{rel!r}] = {long_string(text)},")
    version = time.strftime("%Y-%m-%d %H:%M") + " " + digest.hexdigest()[:8]

    lua = f"""-- fm_bundle {version}: self-extracting factory-hub installer ({len(files)} files).
-- On the hub computer:  import  (then drag this file onto the window),  then:  fm_bundle
-- Running a newer bundle again updates the hub; agents and views then fetch the new code.
local VERSION = {version!r}
local FILES = {{
{chr(10).join(entries)}
}}

local function writeFile(p, s)
  local d = fs.getDir(p)
  if d ~= "" and not fs.exists(d) then fs.makeDir(d) end
  local h = assert(fs.open(p, "wb"))
  h.write(s)
  h.close()
end

print("fm_bundle " .. VERSION)
-- computers have ~1 MB of disk: drop the previous backup before unpacking
if fs.exists("/fm/code.old") then fs.delete("/fm/code.old") end
if fs.exists("/fm/stage") then fs.delete("/fm/stage") end
local n = 0
for path, data in pairs(FILES) do
  writeFile("/fm/stage/" .. path, data)
  n = n + 1
end
writeFile("/fm/stage/.commit", "bundle " .. VERSION)
if fs.exists("/fm/code") then
  fs.move("/fm/code", "/fm/code.old")
  print("previous code kept in /fm/code.old")
end
fs.move("/fm/stage", "/fm/code")
print(n .. " files written to /fm/code")

if not fs.exists("/fm/hub_settings.lua") then
  fs.copy("/fm/code/hub/settings_default.lua", "/fm/hub_settings.lua")
  print("created /fm/hub_settings.lua (edit it to taste)")
end
writeFile("/startup.lua", [[
-- factory hub
while true do
  shell.run("/fm/code/hub/main.lua")
  print("hub stopped; restarting in 10 s (Ctrl+T to stay in the shell)")
  sleep(10)
end
]])
if not os.getComputerLabel() then os.setComputerLabel("hub") end
print("Hub installed. Rebooting in 3 s...")
sleep(3)
os.reboot()
"""
    OUT.parent.mkdir(exist_ok=True)
    OUT.write_text(lua, encoding="utf-8", newline="\n")
    print(f"{OUT.relative_to(ROOT)}: {len(files)} files, {OUT.stat().st_size // 1024} KB, version {version}")


if __name__ == "__main__":
    main()
