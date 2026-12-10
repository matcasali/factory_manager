# Factory control network (CC:Tweaked)

One hub monitors and switches every factory in the base. Factories register themselves the first
time their computer boots; the only manual step is the computer label (`metals/iron_smelter`).

```
VIEWS     monitor wall · factory screens · pocket · chat box · Display Link signs · Smart Glasses HUD
HUB       registry · desired state · counters -> rates + 1 h history · stock rules · load shedding · code server
PROTOCOL  signed (HMAC-SHA256), versioned, replay-protected rednet messages over ender modems
AGENT     identical runtime everywhere; behaviour = profile (default + overrides) built from drivers
```

Target: Minecraft 1.21.1, CC:Tweaked 1.120.2, Advanced Peripherals 0.8.1a (Craftoria 1.37.0).
Start with [SETUP.md](SETUP.md).

## Layout

| Path | What |
|---|---|
| [src/lib/](src/lib/) | `sha256` (pure Lua, HMAC), `net` (framing, signing, replay protection), `store` (atomic saves), `util`, `ui` (palette, canvas, sparklines), `client` (view subscription) |
| [src/agent/](src/agent/) | Agent runtime, profile loader, local factory screen |
| [src/drivers/](src/drivers/) | One file per driver: `probe` / `init` / `read` / `apply` |
| [src/profiles/](src/profiles/) | `default.lua` and per-factory or per-group overrides |
| [src/hub/](src/hub/) | Hub: registry and rates, control (switches, rules, shedding), commands, code server |
| [src/views/](src/views/) | Dashboard wall, pocket remote, chat box, signs, HUD |
| [src/boot/](src/boot/) | Netboot loader (`startup.lua`) and installer |
| [tools/bundle.py](tools/bundle.py) | Packs `src/` into `dist/fm_bundle.lua`, a one-file hub installer you drag onto the computer |
| [tests/](tests/) | Multi-computer integration test that runs on the real Cobalt VM |

## Protocol

| Message | Direction | Body |
|---|---|---|
| `HELLO` | agent -> hub | label, profile, code version, sensors, switches, priority, produces, desired |
| `WELCOME` | hub -> agent / view | role = hub, desired, report interval, current code version |
| `REPORT` | agent -> hub | state, counters (monotonic, saved on disk), counter series id, gauges, flags, desired, actual |
| `SET` | hub -> agent | desired, why |
| `ACK` / `FAULT` | agent -> hub | desired, actual, error |
| `PING` / `REBOOT` | hub -> agent | ask for a HELLO / reboot to fetch new code |
| `SUB` / `STATE` / `HIST` / `EVENT` | view <-> hub | subscription, snapshot, 1 h primary series, fault/recovery events |
| `CMD` / `RESULT` | view <-> hub | command line and its output |
| `CODE_REQ` / `CODE_MANIFEST` | loader <-> hub | signed list of file hashes for the role |

Every message is `{ fm = 1, d = serialized, m = HMAC(secret, d) }`. The receiver checks the MAC before
deserializing, that the signed sender matches the rednet sender, that the sequence number (the
sender's wall clock in ms, forced increasing) is newer than the last one seen from that sender, and
that it is within two minutes of its own clock. Agents obey only the hub that welcomed them. Files are
sent unsigned and checked against the hashes in the signed manifest.

Driver interface:

```lua
return {
  kind = "sensor" | "actuator",
  probe = function(peripheralName, ctx) return cfgOrNil end,   -- auto-discovery (optional)
  init  = function(cfg, ctx) return state or nil, err end,     -- resolve peripherals; state.uses = { names }
  read  = function(state, report, ctx) ... end,                -- sensor: ctx.add / gauge / flag / active
                                                               -- actuator: return actual on/off (or nil)
  apply = function(state, on, ctx) return true or nil, err end, -- actuators only
}
```

## Tests

`tests/run.ps1` extracts Cobalt (the Lua VM inside CC:Tweaked) and the real CraftOS ROM from your
CC:Tweaked jar, then simulates a hub, five netbooting agents, a pocket view and a command client with
mock peripherals and a virtual clock. It covers netboot, metering, switching via chat and touch, stock
rules, load shedding, replay/forgery/tampering, offline alerts, hub and agent reboots, the floppy
installer, a mocked GitHub update, the signs and the HUD. `test_bundle.lua` installs a blank hub from
the bundle, netboots an agent from it, and checks that a second bundle updates both.

```powershell
.\tests\run.ps1 -Jar "<your instance>\minecraft\mods\cc-tweaked-1.21.1-forge-1.120.2.jar"
```

Rendered screens (`dashboard.txt`, `dashboard_detail.txt`, `factory_screen.txt`, `pocket.txt`) and
all computer logs are written to `tests/out/`. The simulation uses mocks for the mod peripherals, so
it can't confirm their real APIs; [SETUP.md](SETUP.md) lists the in-game checks.
