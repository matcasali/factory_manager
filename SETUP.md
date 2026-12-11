# Setup guide

For the touch screen and per-factory switches in depth, see [CONTROL.md](CONTROL.md). For writing
profiles and drivers, see [PROFILES.md](PROFILES.md); every option is listed in [REFERENCE.md](REFERENCE.md).

Everything talks over **ender modems**, so the hub and factories can be anywhere, in any dimension.
The only manual step per factory is giving its computer a label.

## 0. Before you start

- **Chunkloading.** A computer only runs while its chunk is loaded. Force-load (FTB Chunks) the hub's
  chunk and every factory chunk. Your team has 25 force-loaded chunks; offline force-loading needs the
  `ftbchunks.chunk_load_offline` rank permission, so ask an admin if factories should run while you're
  offline. A factory whose chunk unloads shows as *stale*, then *offline*, and resumes on its own.
- **Protection.** Other players can open an unprotected computer and read `/fm/config`, which holds
  the network secret. Keep every computer (and the installer floppy) inside claimed chunks with
  block interaction protected.
- **Code source.** Either drag one file onto the hub (no GitHub needed, section 1A), or push this
  repository to GitHub and let the hub download `src/` from it (section 1B, which also gives you
  `update` from the hub prompt). You can switch from 1A to 1B at any time.

## 1. The hub

Blocks: advanced computer, ender modem, an **ME Bridge connected to your main ME network** (for stock
rules and base-wide numbers), a disk drive. Optional: an 8x6 advanced monitor wall and a Chat Box
attached to the same computer, if you want them to run inside the hub process.

### 1A. Without GitHub: the bundle file

On your PC, in this folder: `python tools/bundle.py`. That writes `dist/fm_bundle.lua`, the whole of
`src/` in one ~160 KB file. On the hub computer:

```
import                <- then drag dist/fm_bundle.lua from your file explorer onto the Minecraft window
fm_bundle             <- unpacks to /fm/code, writes /startup.lua, labels the computer "hub", reboots
```

**Updating:** rebuild the bundle, hold Ctrl+T on the hub until you get a shell prompt (twice: once for
the hub, once for the restart loop), then `import`, drag the new file in (answer `yes` to overwrite), and
`fm_bundle` again. The old code is kept in `/fm/code.old`. When the hub comes back, agents and views
see the new code version and fetch it themselves. (`update` and `rollback` at the `hub>` prompt are for
the GitHub route only.)

### 1B. With GitHub

With the code on GitHub, you change it on your PC, push, and type `update` on the hub (or
`$fm update` in chat, or from the pocket computer). No more dragging files in.

**1. Put this folder on GitHub (once).** Create a **public** repository on github.com, for example
`factory-manager`, with no README. Then, in this folder:

```powershell
git init -b main
git add .
git commit -m "Factory manager"
git remote add origin https://github.com/<you>/factory-manager.git
git push -u origin main
```

Only `src/` is downloaded by the hub. The test files and `dist/` are ignored or unused. No secret is
in the repository: the network secret is generated on the hub and stays there.

**2. Point the hub at it.** If the hub was installed from the bundle, keep it. Hold Ctrl+T twice,
run `edit /fm/hub_settings.lua`, set

```lua
github = { repo = "<you>/factory-manager", branch = "main", path = "src/", token = nil },
```

save, and `reboot`. For a fresh hub instead of the bundle:

```
wget run https://raw.githubusercontent.com/<you>/factory-manager/main/src/boot/install.lua hub <you>/factory-manager
```

**3. Test it.** At `hub>` type `update`. It prints `fetched N files at <commit>`. Agents and views
whose code changed reboot and fetch it from the hub. Nothing else needs GitHub access: only the hub
talks to GitHub.

**Day to day:** edit files under `src/` (profiles, drivers), then `git add .`,
`git commit -m "..."`, `git push`, and `update` on the hub. If an update breaks something, `rollback`
restores the previous code (kept in `/fm/code.old`).

**Errors from `update`:**

| Message | Fix |
|---|---|
| `set github.repo in /fm/hub_settings.lua` | The `repo` line still says `your-name/your-repo` |
| `HTTP API disabled` | The server has CC:Tweaked's HTTP turned off (`http.enabled` in the server's `computercraft-server.toml`). Ask an admin, or keep using the bundle. |
| `Not Found` / 404 | Repo name or branch is wrong, or the repo is private without a token |
| `rate limit` / 403 | GitHub allows 60 API calls an hour per IP without a token, shared by everyone on the server's IP. Wait, or add a token (below). |
| `no files under 'src/'` | `path` doesn't match the folder layout in the repo |

**Token (only for a private repo or rate limits):** on github.com go to Settings, Developer settings,
Fine-grained tokens. Give it access to this one repository with **Contents: Read-only** and nothing
else, and put it in `token = "github_pat_..."`. It is stored in plain text on the hub, so the hub must
be in a protected claim. Leave it out for a public repo.

### 1C. After installing (either route)

1. `edit /fm/hub_settings.lua`: set `power.group` (see below), and turn on
   `embed.dashboard` / `embed.chatbox` if the wall or chat box is attached to the hub.
2. `reboot`. The hub generates the network secret on first start.
3. Put a floppy in the disk drive and type `floppy` at the `hub>` prompt. This writes the installer and
   the secret to the disk.

Type `help` at the prompt for the command list. The top line shows online modules, stored power,
subscribed views and how many forged or replayed messages were rejected.

## 2. A factory (agent)

Blocks: a computer, an ender modem on it, and a **wired modem network** from the computer to whatever
should be measured or switched.

```
label set metals/iron_smelter        <- group path / name; this is the only manual step
disk/install agent                   <- with the hub's installer floppy in an adjacent drive
```

Or, on the GitHub route, without the floppy (asks for the secret, which `secret` shows on the hub
terminal):

```
wget run https://raw.githubusercontent.com/<you>/<repo>/main/src/boot/install.lua agent <you>/<repo>
```

The computer reboots, downloads its code and profile from the hub, registers itself and appears on
every view. Group switches come from the label: `metals/iron_smelter` is switched by `modules metals off`.

### What the default profile does with what it finds

| Attached to the wired network | Becomes |
|---|---|
| ME Bridge + a **barrel** | `me_import`: each report empties the barrel into ME and counts every item per factory (`item:<id>` counters). Point the factory's output at the barrel. |
| **Chest** | `inventory_buffer`: fill level and `output_full` flag (nothing is moved). |
| Energy Detector | `energy_detector`: FE flow, counted as `fe:out`. |
| Anything with getEnergy / getEnergyCapacity (Powah cell, Mekanism machine, generic FE block) | `energy_storage`: energy and capacity gauges, `no_power` flag. |
| A monitor | The local factory screen (works without the hub). |

Switching, picked automatically in this order:

1. **Redstone Relays** on the network: the relay outputs a signal on all sides to **stop** the factory.
2. **Mekanism machines** with redstone control: mode `DISABLED` = run, `HIGH` = stop (no real redstone
   signal may reach them).
3. Otherwise the **computer's own free sides** (sides with no peripheral) emit a signal to stop.

If a factory runs on a signal instead, or switches some other way, write a profile (next section).
An agent that keeps producing while switched off raises a `still_running` fault after a 30 s grace
period, which is how a wrong switch method shows up.

### Custom profiles

Create `src/profiles/<label>.lua` (for one factory) or `src/profiles/<group>/_group.lua` (for every
factory in a group), push, then run `update` on the hub. Lookup order for `metals/ore/crusher`:
`profiles/metals/ore/crusher.lua`, `profiles/metals/ore/_group.lua`, `profiles/metals/_group.lua`,
`profiles/default.lua`.

See [src/profiles/metals/iron_smelter.lua](src/profiles/metals/iron_smelter.lua): output counted with
`me_import` from one barrel, switched by `power_gate`, with a `collect` hook for custom maths.
All driver options are documented at the top of each file in [src/drivers/](src/drivers/).

Useful profile keys: `priority` (load shedding), `produces` (so stock rules find the factory before it
has produced anything), `primary` (which counter the sparkline shows), `discover = false` (only use the
sensors you list), `switch = false` (monitor only), `signal_when = "on"` on a redstone switch.

## 3. Views

Install on their own computers (each needs an ender modem):

```
disk/install view dashboard      main wall (advanced monitors, e.g. 8x6; text size is automatic; touch)
disk/install view pocket         advanced pocket computer, ender modem upgrade (see below)
disk/install view chatbox        Chat Box: toasts on faults/recoveries, chat commands
disk/install view signs          Create Display Links: 2-3 headline numbers
disk/install view hud            Smart Glasses: empty when healthy, problem lines otherwise
```

Or set `embed.<view> = true` in the hub settings to run them inside the hub when the monitor / chat
box / display link is attached to the hub itself.

### Pocket computer

You need an **advanced** pocket computer (plain ones have no touch or colour) with an **ender modem**
upgrade: craft the pocket computer together with an ender modem.

1. Turn the pocket on once (right-click with it, then Esc). This gives it a computer ID; it can't be
   written to before that.
2. Put the **pocket computer itself** into the hub's disk drive, in place of the floppy. CC:Tweaked
   mounts a pocket computer in a drive like a floppy.
3. At `hub>` type `floppy`. The installer and the secret are written straight onto the pocket.
4. Take the pocket out, open it and run `install view pocket`. It reboots, fetches the pocket view from
   the hub and shows the module list. The installer copy and the loose secret file are deleted.

With the GitHub route you can instead run this on the pocket and type in the 64-character secret that
`secret` shows on the hub:
`wget run https://raw.githubusercontent.com/<you>/<repo>/main/src/boot/install.lua view pocket <you>/<repo>`

Using it:

| Do | Effect |
|---|---|
| Tap a module | Detail page: state, want / actual, last-hour graph, rates, energy, alerts |
| Tap **ON** / **OFF** / **REBOOT** | Same as the dashboard buttons. The result shows on the bottom line |
| Tap **<** or press Backspace | Back to the list |
| Tap **!** (top right) | Show only modules with problems; tap again for all |
| Mouse wheel or arrow keys | Scroll the list |

The pocket runs while it's in your inventory, anywhere and in any dimension (ender modem). If it shows
**no hub**, the hub is down or the pocket was installed with an old secret: repeat steps 2-4. Keep it
safe: like the floppy, it holds the network secret, and anyone holding it can switch your factories.

Per-computer view settings go in `/fm/view_settings.lua`:

```lua
return {
  dashboard = { monitor = "auto", side_rotate = 15 },
  chatbox = { players = { "YourName" }, prefix = "$fm", kinds = { fault = true, recover = true } },
  signs = { links = { ["Create_DisplayLink_0"] = { "power", "online", "item:minecraft:iron_ingot" } } },
  hud = { x = 6, y = 6 },
}
```

The chat box only accepts commands from, and only toasts, the players listed in `players`.
In chat: `$fm modules metals off`, `$fm power`, `$fm alerts`.

Dashboard: tap a tile for its detail page (ON / OFF / REBOOT, outputs, gauges, alerts, rules), tap the
header to go back, tap a group's name for its page (totals and members), its `ON`/`OFF` chip to switch
the whole group and `[-]` to fold it, tap the side panel title to rotate it. Groups nest
(`mob/dreadful/fire` sits in DREADFUL inside MOB). Healthy tiles are dim; problems are bright red or amber.

## 4. Commands

```
modules                               list everything
modules <target> on|off|toggle|status target = master | group (metals) | label | unique name
modules <group> on all                also clear individual "off" switches inside the group
modules <target> priority <n>         load-shedding priority (lower is shed first; >= 100 never)
modules <label> forget | reboot
groups                                group tree with totals (groups nest: mob/dreadful/fire)
groups <path>                         one group's counters (* = measured for the group) and members
rules                                 list stock rules
rules add minecraft:iron_ingot 50k 100k
rules del minecraft:iron_ingot
power | alerts | events
update | rollback                     pull src/ from GitHub (agents and views reboot to fetch it)
floppy | secret
```

A module runs only if master, every group above it and the module itself are on, no stock rule
says its products are full, and load shedding hasn't turned it off. The dashboard and
`modules ... status` say which of these is holding a module off.

**Stock rules** use the hub's ME Bridge, querying only the rule items. A rule switches every factory
whose counters show it produced that item (or whose profile lists it in `produces`). A factory that
makes several ruled items keeps running while any of them is below its high mark.

**Load shedding** reads stored power from the modules in `power.group` (default `power`, so label your
energy-cell monitor `power/main` or similar). Below 20 % it turns off the lowest priority tier, one
tier per minute; above 50 % it brings them back one tier per minute. The power group itself and
priority >= 100 are never shed.

## 5. In-game checks for APIs I couldn't confirm

Run these once in the `lua` prompt on a computer with the block attached:

| What | Test | If it differs |
|---|---|---|
| ME Bridge import argument order | Put 1 cobblestone in a barrel on the network, run `peripheral.call("<bridge>", "importItem", "<barrel>", { name = "minecraft:cobblestone" })` and expect `1` | Swap the two arguments in `IMPORT_ARGS` in [src/drivers/me_import.lua](src/drivers/me_import.lua) |
| `getItem` result fields | `peripheral.call("<bridge>", "getItem", { name = "minecraft:cobblestone" })` | The hub reads `count`, then `amount` ([src/hub/control.lua](src/hub/control.lua), `meAmount`) |
| ME storage getters | `peripheral.getMethods("<bridge>")` | Rename them in `CT.meTick` |
| Peripheral type names | `peripheral.getType("<name>")` for the detector, bridge and chat box | Patterns are `energy`, `me_?bridge` and `chat_?box`, case-insensitive |
| Mekanism redstone modes | `peripheral.call("<machine>", "getRedstoneMode")` | Set `on_mode` / `off_mode` in the switch config |
| Redstone Relay | `peripheral.call("<relay>", "setAnalogOutput", "top", 15)` lights the top side | Adjust `drivers/redstone.lua` |
| Chat Box | `$`-prefixed messages hidden from a second player; `sendToast("x", "y", "<you>")` arrives | Change `prefix`; edit `sendOne` in [src/views/chatbox.lua](src/views/chatbox.lua) |
| Smart Glasses | See the header of [src/views/hud.lua](src/views/hud.lua) | Fix `drawText` |
| Display Link | `getSize()` returns rows, columns | Swap them in [src/views/signs.lua](src/views/signs.lua) |

## 6. Troubleshooting

- **Agent prints "hub unreachable, using cached code".** The ender modem is missing, the hub is down, or
  the secret differs. Rejected messages are counted in the hub's top line (`rej`).
- **Factory shows `missing:<name>`.** A configured peripheral isn't on the network; check names with
  `peripherals` on the agent. Agents rebuild their drivers 2 s after any peripheral attaches or detaches.
- **`export_blocked`.** The barrel has items but ME accepts none: ME is full or the bridge is on the
  wrong network.
- **`no_output` / `low_rate` warnings.** Switched on but nothing came out for 10 minutes, or the
  10-minute rate is under 25 % of the usual rate. Thresholds are in `health` in the hub settings.
- **Logs.** Errors are appended to `/fm/log.txt` on every computer.

## 7. Performance notes

The server runs all computers on one thread with 5 ms of main-thread time per tick, so:

- Agents are event-driven and read their sensors once per report (5 s), issuing peripheral calls in
  parallel so they finish in about one tick. ME is only ever queried per item, never with a full scan.
- Each 2 KB report costs about 3 ms of HMAC on Cobalt. With 50 agents that's about 3 % of the shared
  computer thread. Raise `report_interval` in the hub settings if the server is busy.
- Code updates are content-addressed: agents only download files whose hash changed, and the files
  aren't re-signed per download.
