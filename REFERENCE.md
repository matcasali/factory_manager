# Profile and driver reference

Every profile key and driver option, without the explanations. Explanations and examples are in
[PROFILES.md](PROFILES.md). `name` means a peripheral name as shown by `peripherals`; `"auto"` means
the first matching peripheral on the computer's network.

## Profile

File: `src/profiles/<label>.lua`, else `<group>/_group.lua` up the label path, else `default.lua`.

| Key | Type | Default | Meaning |
|---|---|---|---|
| `extends` | profile name | `"default"` | Parent profile |
| `priority` | number | `50` | Load shedding order: lower is paused first; `>= 100` never paused |
| `produces` | list of item ids | learned from counters | Items this factory makes (for stock rules) |
| `primary` | counter key | busiest output | Counter shown in sparklines and used for "no output" checks |
| `default_on` | bool | `true` | State before the hub has ever answered |
| `report_interval` | seconds | `5` | Time between reports |
| `active_window` | seconds | `60` | No activity for this long: "running" becomes "idle" |
| `screen` | bool | `true` | Draw the local status screen on a monitor |
| `discover` | bool | `true` | Add drivers for unnamed peripherals automatically |
| `discover_buffers` | list of type patterns | `{ "barrel" }` | Inventories that become `me_import` (needs an ME Bridge) |
| `discover_inventories` | list of type patterns | `{ "chest" }` | Inventories that become `inventory_buffer` |
| `sensors` | table: id -> config | `{}` | Named sensors. `id = false` removes an inherited one |
| `switch` | config, list of configs, or `false` | `{ driver = "auto" }` | How to switch the factory |
| `collect` | `function(ctx, report)` | none | Runs after all drivers, before the report is sent |

Merge rules: plain values and lists replace the parent's. Key/value tables merge. `sensors` merges
per id. `switch` and `collect` replace.

Discovery order (first match wins per peripheral): `me_import`, `energy_detector`, `energy_storage`,
`inventory_buffer`.

`switch = { driver = "auto" }` uses the first that exists: every Redstone Relay (all sides), else every
Mekanism machine with redstone control, else the computer's free sides. A signal means off.

## Sensors

Every sensor also takes:

| Option | Default | Meaning |
|---|---|---|
| `driver` | required | Driver name |
| `group` | none | Group path (e.g. `"mob/dreadful"`): counters and gauges go to that group instead of this factory. Flags stay here. A group's figure for a key is its own measurement if it has one, else the sum below it |

### `me_import`
Empties a buffer into ME through an ME Bridge and counts what moved. It keeps asking (up to 32
times per item or fluid per report) while each call still moves something, because some sources
cap one call (a Mekanism tank gives at most its tier's output, e.g. 16000 mB for an elite tank).

| Option | Default | Meaning |
|---|---|---|
| `from` | required* | Item buffer `name` (a tank here is treated as `fluid_from`) |
| `bridge` | `"auto"` | ME Bridge `name` |
| `items` | all items found | List of item ids; `*` wildcards allowed |
| `exclude` | none | Item ids to leave in the buffer; `*` wildcards allowed |
| `fluid_from` | none | Fluid tank `name` to empty into ME (CC tanks and Mekanism tanks) |
| `fluids` | all fluids found | List of fluid ids (exact) |
| `chem_from` | none | Chemical tank `name` to empty into ME |
| `chemicals` | required with `chem_from` | List of chemical ids (exact) |

\* at least one of `from`, `fluid_from`, `chem_from`.
Counters: `item:<id>`, `fluid:<id>`, `chem:<id>`. Flags: `export_blocked`, `output_full`,
`me_offline`, `me_error`.

### `energy_detector`
FE flow through an Energy Detector, integrated into a counter.

| Option | Default | Meaning |
|---|---|---|
| `detector` | `"auto"` | Energy Detector `name` |
| `counter` | `"fe:out"` | Counter key (e.g. `"fe:in"` for a generator) |
| `active` | `true` | Treat non-zero flow as activity |

Gauge: `fe_out_rate` for `fe:out`, `fe_in_rate` for `fe:in` (`<counter>_rate`), in FE/t.

The detector only reports what went through in the previous tick, so the agent reads it every
tick and averages over the report. A single reading per report misses loads that draw in bursts.
The flow only counts what passes through the detector: power reaching the machine by another
side, cable or flux point isn't seen.

### `energy_storage`
Energy stored in anything with `getEnergy` / `getEnergyCapacity`.

| Option | Default | Meaning |
|---|---|---|
| `target` | first found | Storage `name` |
| `low` | `0.01` | Fraction below which `no_power` is raised; `false` = never |

Gauges: `energy`, `energy_max` (summed over storages). Flag: `no_power`.

### `inventory_buffer`
Fill level of an inventory; nothing is moved.

| Option | Default | Meaning |
|---|---|---|
| `target` | required | Inventory `name` |
| `role` | `"output"` | `"output"`: flag `output_full` when every slot is used. `"input"`: flag `no_input` when empty |
| `count` | `false` | Also count items as they appear (`item:<id>`); increases only |

Gauge: `buffer_fill` (0..1, by slots).

### `tank_level`
Fill level of a fluid tank (CC `fluid_storage`).

| Option | Default | Meaning |
|---|---|---|
| `tank` | required | Tank `name` |
| `fluid` | all fluids | Only count this fluid id |
| `capacity` | none (Mekanism tanks report it) | Tank size in mB; needed for a fill fraction |
| `role` | `"output"` | `"output"`: flag `output_full` at `high`. `"input"`: flag `no_input` at `low` |
| `low` | `0.05` | Fraction for `no_input` |
| `high` | `0.95` | Fraction for `output_full` |
| `gauge` | `"tank_fill"` | Gauge name (fraction with `capacity`, else mB) |

### `fluid_transfer`
Moves fluid from one tank to another and counts it (e.g. XP buffer to an ender tank), with CC alone:
the source pushes or the destination pulls, whichever works. No ME Bridge involved. Mekanism tanks
can't be `from` or `to`: CC only gets a read-only view of them, so the sensor fails to start and the
hub says why. Use a non-Mekanism tank (e.g. a Create fluid tank) there; `tank_level` can still watch
a Mekanism tank.

| Option | Default | Meaning |
|---|---|---|
| `from` | required | Source tank `name` |
| `to` | required | Destination tank `name` |
| `fluids` | all fluids found | List of fluid ids (exact) |
| `limit` | as much as fits | Most mB per fluid per report |
| `counter` | `"fluid:<id>"` | Counter key |
| `used` | `false` | `true`: count it as usage (`use:fluid:<id>`), for fluid fed into a machine |

Gauges: `fluid_moved`, `source_mb`. Flag: `transfer_blocked`.

### `feeder`
Keeps a factory's input stocked with items and/or fluids and counts what it puts in as usage
(`use:item:<id>`, `use:fluid:<id>`). Feeds nothing while the factory is switched off.

| Option | Default | Meaning |
|---|---|---|
| `to` | required | The machine or its input chest/tank. With `items` it must be an inventory computers can list |
| `from` | required | Source chest/barrel/tank `name`, or `"me"` for the ME system |
| `bridge` | `"auto"` | ME Bridge, only with `from = "me"` |
| `items` | `items` or `fluids` | `{ ["id"] = keep, ... }`: keep up to that many in `to`. `{ "id", ... }`: as many as `to` takes. `*` wildcards only with a chest source |
| `fluids` | `items` or `fluids` | `{ ["id"] = mB, ... }`: keep up to that many mB in `to`. `{ "id", ... }`: as much as `to` takes. Exact ids only |
| `to_slot` | any slot | Only put items into this slot of `to` |
| `limit` | none | Most of each item (or mB of each fluid) per report |

Fluids:
- From `"me"` the ME Bridge puts the fluid in itself, so `to` can be a Mekanism machine.
- From a tank, CC moves it (like `fluid_transfer`), so neither end may be Mekanism.
- A keep amount needs `to` to show its level: `tanks()`, or `getStored()` on a Mekanism tank.
  Mekanism machines show neither: list the fluid without an amount (`fluids = { "minecraft:lava" }`)
  and it is filled as far as the machine takes.
- Each report keeps asking (up to 32 times per fluid) while something still moves, so a per-call
  cap on either side doesn't slow it down.

Counters: `use:item:<id>`, `use:fluid:<id>`. Gauges: `fed` (items), `fed_mb` (fluid). Flags:
`feed_empty` (an input ran out in `to` and in the source), `feed_blocked` (below its keep amount,
the source has it, nothing went in), `me_offline`.

## Switches

### `redstone`
Redstone from the computer's sides or a Redstone Relay.

| Option | Default | Meaning |
|---|---|---|
| `relay` | none (computer sides) | `"auto"` or a Redstone Relay `name` |
| `sides` | `"all"` with a relay, `"free"` without | `"all"`, `"free"` (sides with no peripheral), or a list like `{ "back", "top" }` |
| `signal_when` | `"off"` | `"off"`: signal stops the factory. `"on"`: signal runs it |
| `strength` | `15` | Signal strength 1-15 |

### `power_gate`
Sets an Energy Detector's transfer limit to 0 when off.

| Option | Default | Meaning |
|---|---|---|
| `detector` | `"auto"` | Energy Detector `name` |
| `on_limit` | limit found at first start | FE/t limit when on |

### `mek_redstone_mode`
Sets Mekanism machines' redstone control mode.

| Option | Default | Meaning |
|---|---|---|
| `machines` | `"all"` | `"all"` on the network, or a list of `name`s |
| `on_mode` | `"DISABLED"` | Mode when on |
| `off_mode` | `"HIGH"` | Mode when off |

### Switch forms

```lua
switch = { driver = "auto" }
switch = { driver = "redstone", ... }
switch = { { driver = "power_gate", ... }, { driver = "redstone", ... } }   -- all of them
switch = false                                                             -- monitor only
```

## `collect(ctx, report)`

| `report.` | |
|---|---|
| `counters` | key -> total (read only; use `ctx.add`) |
| `gauges` | key -> number (read / write) |
| `flags` | name -> true (read / write) |
| `active`, `active_recent` | bool |
| `desired`, `actual` | bool (`actual` may be nil) |
| `state` | set to force `"running"`, `"idle"`, `"off"` or `"fault"` |

| `ctx.` | |
|---|---|
| `add(key, n)` | Add to a counter (only up) |
| `gauge(rep, key, v)` | Add to a gauge |
| `gaugeMax(rep, key, v)` | Keep the largest value |
| `flag(rep, name)` | Raise a flag |
| `active(rep)` | Mark activity |
| `now()` | Milliseconds (UTC) |
| `log`, `warn`, `debug` | Logging |
| `label`, `profile` | This computer's label and merged profile |

`report.groups`: group path -> `{ counters, gauges }` for sensors with `group = ...`.

## Keys and flags

Counter key prefixes: `item:`, `fluid:`, `chem:` (outputs: used by stock rules and health checks),
`use:` + one of those (usage, shown as "used ..."; never an output), `fe:` (shown as FE/t), anything
else (shown and graphed only).

FE keys are seen from the power network: `fe:in` is power put into it (generators), `fe:out` is power
taken out of it (consumers, the `energy_detector` default). "Top consumers" and the group power
figures use `fe:out`.

Gauges with meaning to the hub: `energy`, `energy_max` (energy bar; stored power for the power group),
`fe_out_rate` (top consumers).

Rates are shown two ways, items and mB per minute and FE per tick:
- **now**: over the last report (5 s). Use it to see at once whether a change did anything.
- **avg**: smoothed over about 2 minutes on the hub (about 1 minute on a factory's own screen).
  Alerts and the tile values use this one.

The dashboard detail and group pages have `now`, `avg` and `last hour` columns; `avg` is dropped
when the page is narrow. The pocket and the factory screen show the average in grey and "now" in
white at the right edge, with the average left out when there is no room.

| Flag | Severity |
|---|---|
| `missing:<name>`, `error:<name>`, `driver:<name>`, `switch_mismatch`, `still_running` | fault |
| `output_full`, `no_input`, `no_power`, `export_blocked`, `me_offline`, `me_error`, `cannot_switch`, `transfer_blocked`, `feed_empty`, `feed_blocked`, any other | warning |

## Groups

Label `a/b/c`: factory `c` in group `a/b`, inside group `a`. Any depth.

| Where | Shows |
|---|---|
| `groups` (hub prompt, chat, pocket) | The tree with running count, faults, power, main output |
| `groups <path>` | Every counter of the group (`*` = measured for the group), its gauges and members |
| `modules <path> on/off/on all` | Switches every factory below the path |
| Dashboard group row | `[-]` fold, name (opens the group page), totals, `ON`/`OFF` chip |
| Dashboard / pocket group page | Counts, graph, TOTALS (blue = measured for the group), gauges, MEMBERS |
