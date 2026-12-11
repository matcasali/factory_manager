# Profiles and drivers

How to tell a factory computer (an *agent*) what to measure and how to switch it. For a bare list
of every option, see [REFERENCE.md](REFERENCE.md). You usually only need
part 1 (profiles). Part 2 covers writing a new driver when none of the existing ones fits a block.

- [How an agent works](#how-an-agent-works)
- [Part 1: Profiles](#part-1-profiles)
- [Part 2: Drivers](#part-2-drivers)
- [Reference](#reference)

---

## How an agent works

```
computer label            metals/iron_smelter
      |
profile                   profiles/metals/iron_smelter.lua  (or a group profile, or default)
      |
drivers                   sensors: me_import, energy_detector, ...   switch: power_gate, redstone, ...
      |
every 5 s: a report       counters (totals that only go up), gauges (current values), flags (problems)
      |
hub                       rates, history, alerts, rules, on/off decisions -> screens
```

- A **profile** is a Lua file that lists which **drivers** to use, with which peripherals.
- A **sensor driver** reads blocks and adds to the report. An **actuator driver** (switch) turns the
  factory on or off and reports back whether it actually is.
- The hub never talks to your machines. It only sees reports, and only sends on or off.

---

## Part 1: Profiles

### 1.1 Which profile a computer uses

The label picks the file. For the label `metals/ore/crusher`, the agent uses the first of these that
exists:

1. `src/profiles/metals/ore/crusher.lua`: this one factory
2. `src/profiles/metals/ore/_group.lua`: every factory in `metals/ore/`
3. `src/profiles/metals/_group.lua`: every factory in `metals/`
4. `src/profiles/default.lua`

The detail page on the screen shows which profile a factory loaded (`profile ...` in its header).

### 1.2 Inheritance and merging

A profile only lists what differs from its parent:

```lua
return {
  extends = "default",      -- or "metals/_group", or any other profile name
  priority = 30,
}
```

If you leave `extends` out, the parent is `default`. The merge rules are:

| Key | When the child sets it |
|---|---|
| Plain values (`priority`, `discover`, ...) | Replace the parent's |
| `sensors` | Merged **per entry**: each named entry replaces the parent's entry of the same name, and `name = false` removes it |
| `switch` | Replaced as a whole |
| Other tables (`discover_buffers`, ...) | Lists are replaced; key/value tables are merged |
| `collect` | Replaced (only one hook runs) |

For example, take a group profile that adds a power meter to every factory in `metals/`:

```lua
-- profiles/metals/_group.lua
return {
  sensors = { power = { driver = "energy_detector", detector = "auto" } },
  switch = { driver = "power_gate", detector = "auto" },
}
```

and one factory in that group that has no detector:

```lua
-- profiles/metals/hand_fed.lua
return {
  extends = "metals/_group",
  sensors = { power = false },   -- drop the inherited sensor
  switch = { driver = "redstone", sides = { "back" } },
}
```

### 1.3 Find the peripheral names

On the factory computer, stop the agent (Ctrl+T twice), then run:

```
peripherals
```

Names look like `minecraft:barrel_0`, `energy_detector_1`, `mekanism:basic_fluid_tank_0`,
`redstone_relay_0`. A block on a wired network gets its name only when the wired modem touching it
is **right-clicked (red)**. The chat message at that moment also shows the name. Run `reboot` to
start the agent again.

Most options also accept `"auto"`: the first matching peripheral on the network. That's fine when
there is only one.

### 1.4 Sensors

`sensors` maps your own names to a driver and its options:

```lua
sensors = {
  output = { driver = "me_import", from = "minecraft:barrel_0", items = { "minecraft:iron_ingot" } },
  power  = { driver = "energy_detector", detector = "energy_detector_0", counter = "fe:out" },
  water  = { driver = "tank_level", tank = "mekanism:basic_fluid_tank_0", capacity = 32000, role = "input" },
},
```

The name (`output`, `power`, ...) shows up in error flags: `missing:output` means that sensor's
peripheral wasn't found.

**Auto-discovery.** With `discover = true` (the default), the agent also adds drivers for everything
you didn't name. It goes through each peripheral on the network and the first matching rule wins:

| Found | Becomes |
|---|---|
| Inventory matching `discover_buffers` (default `{ "barrel" }`), if an ME Bridge is present | `me_import` (counts and empties it into ME) |
| Energy Detector | `energy_detector` (counter `fe:out`) |
| Anything with `getEnergy` / `getEnergyCapacity` | `energy_storage` |
| Inventory matching `discover_inventories` (default `{ "chest" }`) | `inventory_buffer` (fill level only) |

Peripherals named in `sensors` are skipped by discovery. Set `discover = false` when you want exactly
the sensors you listed and nothing else. That's the safest choice for a factory that shares a wired
network with other things.

### Group figures

Groups come from labels and nest to any depth: `mob/dreadful/fire` is in `mob/dreadful`, which is in
`mob`. Every group gets totals for everything below it (rates, last-hour totals, power use, how many
factories are running), on the dashboard's group rows and group page, the pocket and `groups` on the
hub. Nothing to set up for that.

Some things can only be measured for a group as a whole, like the XP of two farms that share one
ender tank, or the power line feeding every mob farm. Give that sensor `group = "<path>"` and its
numbers go to that group instead of the factory whose computer reads it:

```lua
-- profiles/mob/dreadful/fire.lua (any computer on the right network can do the reading)
sensors = {
  loot  = { driver = "me_import", from = "sophisticatedstorage:barrel_1" },
  power = { driver = "energy_detector", detector = "energy_detector_3" },              -- this farm
  xp    = { driver = "fluid_transfer", from = "xp_buffer_0", to = "ender_tank_0",
            group = "mob/dreadful" },                                                    -- both farms' XP
  main  = { driver = "energy_detector", detector = "energy_detector_9", group = "mob" }, -- every mob farm
},
```

- A group's figure for a counter is what is measured for the group itself, if anything is, and
  otherwise the sum of everything below it. Above, `mob`'s power is the main line's detector, not
  the sum of the farms' detectors (no double counting), while `mob/dreadful`'s power is the sum of
  its farms. Screens draw measured-for-the-group figures in blue.
- Counters and gauges of a group sensor go to the group. Its flags (`missing:xp`,
  `transfer_blocked`...) still show on the factory that reads it, since that's where you fix them,
  and it never makes that factory count as running.
- Use one computer per group measurement. If two computers credit the same counter to the same group,
  both are added.
- The group doesn't need a computer of its own, and its path doesn't have to be above the reading
  computer's label (it usually is).
- Group figures are not used by stock rules; those still go by the factories that make the item.

### 1.5 The switch

```lua
switch = { driver = "auto" }                                     -- default: relays, else Mekanism, else free sides
switch = { driver = "redstone", relay = "redstone_relay_0", sides = { "top" } }
switch = { driver = "redstone", sides = { "back" }, signal_when = "on" }
switch = { driver = "power_gate", detector = "energy_detector_0", on_limit = 100000 }
switch = { driver = "mek_redstone_mode", machines = { "mekanism:crusher_0" } }
switch = { { driver = "power_gate", detector = "auto" }, { driver = "redstone", sides = { "top" } } }  -- both
switch = false                                                   -- monitor only
```

[CONTROL.md](CONTROL.md) part B covers each method, with hand tests and the fault table.

### 1.6 Other profile keys

| Key | Default | What it does |
|---|---|---|
| `priority` | 50 | Load shedding: lower numbers are paused first when stored power is low. 100 or more = never |
| `produces` | learned | Item ids this factory makes, e.g. `{ "minecraft:iron_ingot" }`. Stock rules learn this from the counters anyway; listing it lets a rule find a factory that hasn't produced yet |
| `primary` | busiest | Counter key for the sparkline and "no output" checks, e.g. `"item:minecraft:iron_ingot"` |
| `default_on` | true | State before the hub has ever spoken to this computer |
| `report_interval` | 5 | Seconds between reports. Raise it (10-20) for slow factories |
| `active_window` | 60 | Seconds without activity before "running" shows as "idle" |
| `screen` | true | Draw the local status screen on an attached monitor |
| `discover`, `discover_buffers`, `discover_inventories` | see 1.4 | Auto-discovery |

### 1.7 The `collect` hook: your own maths

`collect(ctx, report)` runs after all drivers have read, before the report is sent. Use it for ratios,
your own flags, or to override the state.

| `report.` | Contents | You may |
|---|---|---|
| `counters` | Every counter total (key -> number). These are this computer's saved totals | Read. To count something new, use `ctx.add(key, n)` |
| `gauges` | Current values from this round (key -> number) | Read, add, change |
| `flags` | Problems (name -> true) | Add (`report.flags.my_flag = true`) or remove |
| `active` | True if a driver saw work this round | Read, set |
| `active_recent` | Active within `active_window` | Read |
| `desired`, `actual` | Wanted and actual switch state (`actual` can be nil) | Read |
| `state` | Unset; set it to force `"running"`, `"idle"`, `"off"` or `"fault"` | Set |

Examples:

```lua
-- energy per item, and a warning when power flows but nothing comes out
collect = function(ctx, report)
  local ingots = report.counters["item:minecraft:iron_ingot"] or 0
  local fe = report.counters["fe:out"] or 0
  if ingots > 0 then report.gauges.fe_per_ingot = fe / ingots end
  if report.desired and (report.gauges.fe_out_rate or 0) > 0 and not report.active_recent then
    report.flags.no_output_with_power = true
  end
end,
```

```lua
-- a tank-fed factory counts as idle (not faulty) when its input tank is empty
collect = function(ctx, report)
  if report.flags.no_input then report.state = report.desired and "idle" or "off" end
end,
```

```lua
-- count something no driver counts: one "batch" each time the output buffer fills up
collect = function(ctx, report)
  if report.flags.output_full and not ctx.wasFull then ctx.add("batch:done", 1) end
  ctx.wasFull = report.flags.output_full
end,
```

`ctx` lasts as long as the agent runs, so you can keep values on it between reports, like `wasFull`
above. Counter keys starting with `item:`, `fluid:` or `chem:` count as output for health checks and
stock rules. Other prefixes are shown and graphed, but nothing else is done with them.

**Flags and how the hub shows them:**
- Flags starting with `missing:`, `error:` or `driver:`, plus `switch_mismatch` and `still_running`,
  are **faults** (red) and make the factory's state `fault`.
- Every other flag is a **warning** (amber). The text shown is the flag name, unless the hub knows a
  nicer one (`output_full`, `no_input`, `no_power`, ...).
- A flag must appear in two reports in a row to raise an alert, and be gone for two to clear it, so a
  one-off blip doesn't spam the chat.

### 1.8 Deploy a profile

**With GitHub** (the normal route):
1. Create or edit the file under `src/profiles/` on your PC.
2. Run `git add .`, `git commit -m "profile for iron smelter"` and `git push`.
3. On the hub, run `update`. Every agent restarts and fetches the new code (screens only restart if
   their code changed).

**Quick test in game:**
1. On the hub, hold Ctrl+T twice to get a shell.
2. Run `edit /fm/code/profiles/<label>.lua`, write the profile and save.
3. Run `reboot`.

The next `update` replaces `/fm/code`, so copy the file into `src/profiles/` and push it too.

### 1.9 Check it worked

1. On the screen, open the factory's detail page. The header should show the profile name, and
   OUTPUT / INPUT and GAUGES should list what the sensors produce.
2. A `missing:<sensor>` alert means a name is wrong or a wired modem isn't red. `error:<sensor>`
   means the driver crashed; the factory computer shows the Lua error.
3. On the factory computer, the terminal shows the log, e.g.
   `profile metals/iron_smelter: 2 sensors, 1 switches`. Errors are also kept in `/fm/log.txt`.
4. More detail: `edit /fm/config`, add `debug = true,` inside the table, save and `reboot`. Drivers
   then log what they read.

### 1.10 Cookbook

**Count output into ME, meter power, cut power to switch** (needs an ME Bridge and an Energy Detector on the factory's network):
```lua
return {
  extends = "default",
  discover = false,
  priority = 30,
  produces = { "minecraft:iron_ingot" },
  sensors = {
    output = { driver = "me_import", from = "minecraft:barrel_0", items = { "minecraft:iron_ingot" } },
    power = { driver = "energy_detector", detector = "energy_detector_0" },
  },
  switch = { driver = "power_gate", detector = "energy_detector_0", on_limit = 100000 },
}
```

**Output chest that players empty by hand** (no ME Bridge):
```lua
return {
  extends = "default",
  discover = false,
  sensors = { output = { driver = "inventory_buffer", target = "minecraft:chest_3", role = "output", count = true } },
}
```

**Input chest, warn when empty:**
```lua
sensors = { ore_in = { driver = "inventory_buffer", target = "minecraft:chest_0", role = "input" } },
```

**Track what a factory uses** (feed its input and count it):
```lua
sensors = {
  coal  = { driver = "feeder", from = "minecraft:chest_1", to = "minecraft:furnace_0", items = { ["minecraft:coal"] = 16 } },
  ore   = { driver = "feeder", from = "me", to = "minecraft:furnace_0", items = { ["minecraft:iron_ore"] = 32 } },
  water = { driver = "fluid_transfer", from = "create:fluid_tank_0", to = "boiler_0", used = true },
  lava  = { driver = "feeder", from = "me", to = "boiler_1", fluids = { ["minecraft:lava"] = 8000 } },
  brine = { driver = "feeder", from = "me", to = "mekanism:chemical_infuser_0", fluids = { "mekanism:brine" } },
},
```
Fluids from ME can go into Mekanism machines; give them no keep amount, since computers can't read
their level.
Usage shows as "used coal", "used water (mB)" next to the outputs (orange on the dashboard), with
rates and hour totals, and adds up per group like everything else. Pipes or hoppers must not also
fill that input, or what they bring in won't be counted.

**Fluid output into ME and tank level:**
```lua
sensors = {
  output = { driver = "me_import", fluid_from = "mekanism:basic_fluid_tank_0", fluids = { "minecraft:lava" } },
  level  = { driver = "tank_level", tank = "mekanism:basic_fluid_tank_0", capacity = 32000 },
},
```

**Generator / power plant** (monitor only, counts what it produces, part of the power group):
```lua
-- label it power/reactor; power.group = "power" in the hub settings sums its storage
return {
  extends = "default",
  switch = false,
  priority = 100,
  sensors = { gen = { driver = "energy_detector", detector = "energy_detector_0", counter = "fe:in" } },
}
```

**Two farms dropping into one barrel** (e.g. a blaze farm and a general mob farm): one computer
per farm, both on the **same wired network** as the barrel and the ME Bridge. Each moves only its own
items; the other's stay in the barrel for the other computer.
```lua
-- profiles/mob/blaze.lua
return { extends = "default", discover = false, switch = false,
  sensors = { loot = { driver = "me_import", from = "minecraft:barrel_0", items = { "minecraft:blaze_*" } } } }
```
```lua
-- profiles/mob/general.lua
return { extends = "default", discover = false, switch = false,
  sensors = { loot = { driver = "me_import", from = "minecraft:barrel_0", exclude = { "minecraft:blaze_*" } } } }
```
`*` matches anything (`"minecraft:blaze_*"` = blaze rods and blaze powder; `"*:*_ingot"` = every
ingot). Keep the two lists exact opposites, or an item ends up counted by neither (it then sits in the
barrel until it fills) or by whichever computer reads first. Use an explicit `switch` on each (never
`"auto"`, which would grab every relay on the shared network).

**Same switch for a whole group**: `profiles/mob/_group.lua`
```lua
return { switch = { driver = "redstone", relay = "auto", sides = { "top" } } }
```

---

## Part 2: Drivers

Write a driver when no existing one can read or switch a block. A driver is one file,
`src/drivers/<name>.lua`. Every agent downloads every driver, and a profile uses it with
`driver = "<name>"`.

### 2.1 The shape of a driver

```lua
local util = require("lib.util")

local D = { kind = "sensor", name = "my_driver" }   -- kind: "sensor" or "actuator"

-- Optional. Used by auto-discovery (sensors only, see 2.6): return a config table if this
-- peripheral is yours, nil otherwise.
function D.probe(name, ctx) end

-- Required. Check the config, find peripherals, return a state table (or nil, "why not").
-- st.uses = { names } tells discovery these peripherals are taken.
function D.init(cfg, ctx)
  return { thing = cfg.thing, uses = { cfg.thing } }
end

-- Sensors: add to the report.  Actuators: return true (on), false (off) or nil (unknown).
function D.read(st, rep, ctx) end

-- Actuators only: make it so. Return true, or nil and an error text.
function D.apply(st, on, ctx) return true end

return D
```

When the agent calls these functions:

| Function | When |
|---|---|
| `init` | At start-up, and again when a peripheral is attached or removed (debounced 2 s). If it returns nil, the agent flags `missing:<sensor name>` |
| `read` | Every report (default 5 s). Sensors and switches all run **in parallel** |
| `apply` | When the desired state changes, at start-up, and at most once a minute while the switch reads back wrong |

### 2.2 What a sensor can report (`ctx`)

| Call | Use it for |
|---|---|
| `ctx.add(key, n)` | Add `n` to a **counter**: totals that only go up, saved on disk, and turned into rates by the hub. Keys are `kind:name`: `item:minecraft:iron_ingot`, `fluid:minecraft:water` (mB), `chem:mekanism:hydrogen`, `fe:out` / `fe:in`, or your own |
| `ctx.gauge(rep, key, v)` | A **current value**, summed if several drivers report the same key (e.g. `energy`) |
| `ctx.gaugeMax(rep, key, v)` | A current value, keeping the largest (e.g. `buffer_fill`) |
| `ctx.flag(rep, name)` | A **problem**. See the severity rules in 1.7 |
| `ctx.active(rep)` | "Work happened this round": drives running/idle and the `still_running` check |
| `ctx.profile` | The merged profile (read-only) |
| `ctx.now()` | Milliseconds (UTC epoch) |
| `ctx.log(...)`, `ctx.warn(...)`, `ctx.debug(...)` | Log lines. `debug` only shows when debug mode is on (1.9) |

Gauges with special meaning:
- `energy` and `energy_max` draw the energy bar. For agents in the power group, they're also summed
  into stored power, which drives load shedding.
- `fe_out_rate` puts the factory in the "Top consumers" list.

Counters must **only go up**. Never call `ctx.add` with a total the block reports (e.g. "items
crafted so far"): add the difference since the last read, the way `energy_detector` integrates a rate.
The hub handles resets itself, using the counter generation.

### 2.3 Rules for drivers

1. **Every peripheral call goes through `util.get(name, "method", ...)`** (returns the value, or nil
   and an error) **or `util.call(...)`** (returns ok, results...). Both use `pcall`, so a broken or
   unloaded block becomes a flag, not a crash.
2. **A missing block is a flag:** `ctx.flag(rep, "missing:" .. name)`, then return.
3. **Few calls per read.** Each peripheral call can cost a game tick. Prefer one `list()` or
   `tanks()` over a call per slot. Never scan the whole ME system: ask for specific items.
4. **No `sleep`, no long loops, no `os.pullEvent`** in `read` or `apply`. They run in parallel with
   the other drivers and the network loop.
5. **Keep state in `st`,** not in globals: two sensors can use the same driver.
6. **Don't guess APIs.** If you aren't sure a method exists or what it returns, check it first in the
   `lua` prompt (2.5) and write down what you assumed in the comment at the top of the file.
7. Put the config options in a comment at the top of the file, as the existing drivers do. That's the
   documentation.

### 2.4 Worked example: `tank_level`

[src/drivers/tank_level.lua](src/drivers/tank_level.lua) reads a tank through CC:Tweaked's built-in
`fluid_storage` peripheral. Most tanks and fluid machines have one. Its `tanks()` method returns a
list of `{ name = ..., amount = mB }`. It reports a fill gauge and flags when the tank is nearly full
or empty.

```lua
local util = require("lib.util")

local D = { kind = "sensor", name = "tank_level" }

function D.init(cfg, ctx)
  if not cfg.tank or not peripheral.isPresent(cfg.tank) then return nil, "tank " .. tostring(cfg.tank) .. " not found" end
  if not util.hasMethod(cfg.tank, "tanks") then return nil, cfg.tank .. " has no tanks() method" end
  return {
    tank = cfg.tank, fluid = cfg.fluid, capacity = cfg.capacity, role = cfg.role or "output",
    low = cfg.low or 0.05, high = cfg.high or 0.95, gauge = cfg.gauge or "tank_fill",
    uses = { cfg.tank },
  }
end

function D.read(st, rep, ctx)
  local list = util.get(st.tank, "tanks")                       -- one call per report
  if type(list) ~= "table" then ctx.flag(rep, "missing:" .. st.tank); return end
  local amount = 0
  for _, t in pairs(list) do
    if not st.fluid or t.name == st.fluid then amount = amount + (t.amount or 0) end
  end
  if st.capacity and st.capacity > 0 then                       -- tanks() has no capacity
    local fill = amount / st.capacity
    ctx.gaugeMax(rep, st.gauge, fill)
    if st.role == "output" and fill >= st.high then ctx.flag(rep, "output_full") end
    if st.role == "input" and fill <= st.low then ctx.flag(rep, "no_input") end
  else
    ctx.gauge(rep, st.gauge, amount)
    if st.role == "input" and amount == 0 then ctx.flag(rep, "no_input") end
  end
end

return D
```

Use it in a profile:

```lua
sensors = { water = { driver = "tank_level", tank = "mekanism:basic_fluid_tank_0", capacity = 32000, role = "input" } },
```

### 2.5 Test a driver by hand: `try`

On the factory computer, stop the agent (Ctrl+T twice), then:

```
/fm/code/agent/try tank_level tank=mekanism:basic_fluid_tank_0 capacity=32000
```

```
tank_level (sensor) initialised
read 1:
  gauge   tank_fill = 0.984
  flag    output_full
...
```

- `key=value` sets config options. Numbers and `true`/`false` are converted, and `a,b,c` becomes a
  list (e.g. `items=minecraft:iron_ingot,minecraft:iron_nugget`).
- For a switch, add `on` or `off`. It applies that state, then prints what the driver reads back:
  ```
  /fm/code/agent/try redstone relay=redstone_relay_0 sides=top off
  ```
- `me_import` really moves items into ME while you try it.
- Run `reboot` afterwards. The agent then puts the switch back to the state the hub wants.

Before writing a driver at all, explore the block in the `lua` prompt:

```lua
peripheral.getType("mekanism:basic_fluid_tank_0")   -- its types, e.g. "fluid_storage"
peripheral.getMethods("mekanism:basic_fluid_tank_0") -- every method it offers
peripheral.call("mekanism:basic_fluid_tank_0", "tanks")
```

A new driver file only reaches the factory computer after `update` on the hub (or a hub reboot after
an in-game edit). `try` uses the copy in `/fm/code` on that computer.

### 2.6 Writing a switch (actuator)

```lua
local util = require("lib.util")

local D = { kind = "actuator", name = "my_switch" }

function D.init(cfg, ctx)
  local name = util.findName(function(n) return util.hasMethod(n, "setSomething") end, cfg.target)
  if not name then return nil, "no target" end
  return { target = name, uses = { name } }
end

function D.apply(st, on, ctx)
  local ok, err = util.call(st.target, "setSomething", on and 1 or 0)
  if not ok then return nil, err end
  return true
end

-- Read the real state from the block, not a copy of what you last set, so a change made
-- by hand shows up as a mismatch and the agent re-applies it.
function D.read(st, rep, ctx)
  local v = util.get(st.target, "getSomething")
  if v == nil then ctx.flag(rep, "missing:" .. st.target); return nil end
  return v ~= 0
end

return D
```

- `read` returning anything other than the desired state raises `switch_mismatch` (a fault), and
  the agent re-applies the state, at most once a minute while it keeps failing.
- If the block can't be read back (plain redstone), return the output you set. The
  `still_running` check (output keeps arriving 30 s after switching off) is then the safety net.
- `setSomething` / `getSomething` are placeholders: use the real methods you found with
  `peripheral.getMethods`.

### 2.7 Auto-discovery for a new sensor

To have the default profile pick up your sensor without naming it in a profile:
1. Give it a `probe(name, ctx)` that returns a config table for peripherals it recognises.
2. Add its name to `SENSOR_DISCOVERY` in [src/agent/profile.lua](src/agent/profile.lua).
   Order matters: the first driver whose probe accepts a peripheral gets it.

Only do this for blocks that are unambiguous. A probe that accepts every `fluid_storage` would grab
every machine on the network, which is why `tank_level` has no probe.

### 2.8 Ship it

1. Save the file in `src/drivers/`.
2. Push it and run `update` on the hub.
3. Test it with `try` on a factory computer.
4. Use it in a profile, then push and `update` again.

If you keep a local test setup, `tests/run.ps1` runs the simulator tests. `tests/test_bundle.lua`
shows how to test a driver against a mock block.

---

## Reference

### Existing drivers

| Driver | Kind | Reads / does | Main options |
|---|---|---|---|
| `me_import` | sensor | Empties an output buffer into ME through the factory's ME Bridge, counting every item (and fluid / chemical) moved | `from`, `items`, `exclude` (both accept `*` wildcards), `bridge`, `fluid_from`, `fluids`, `chem_from`, `chemicals` |
| `energy_detector` | sensor | FE flow through an Energy Detector, counted as `fe:out` | `detector`, `counter`, `active` |
| `energy_storage` | sensor | Energy stored in a cell or machine; `no_power` when nearly empty | see file |
| `inventory_buffer` | sensor | Fill level of a chest; `output_full` / `no_input`; optional counting | `target`, `role`, `count` |
| `tank_level` | sensor | Fill level of a tank; `output_full` / `no_input` | `tank`, `fluid`, `capacity`, `role`, `low`, `high` |
| `fluid_transfer` | sensor | Moves fluid from one tank to another (e.g. XP buffer to an ender tank) and counts it; `transfer_blocked` when nothing fits | `from`, `to`, `fluids`, `limit`, `counter`, `used` (pushes or pulls, whichever works; not Mekanism tanks, which computers can only read) |
| `feeder` | sensor | Keeps a factory's input stocked with items or fluids from a chest/tank or ME and counts it as usage (`use:item:<id>`, `use:fluid:<id>`); pauses while the factory is off | `to`, `from` (`"me"` for ME), `items`, `fluids`, `bridge`, `to_slot`, `limit` |
| `redstone` | switch | Redstone from computer sides or a Redstone Relay | `relay`, `sides`, `signal_when`, `strength` |
| `power_gate` | switch | Energy Detector limit set to 0 when off | `detector`, `on_limit` |
| `mek_redstone_mode` | switch | Mekanism redstone mode (DISABLED = on, HIGH = off) | `machines`, `on_mode`, `off_mode` |

Each driver's file in [src/drivers/](src/drivers/) starts with its full list of options and the API
assumptions it makes.

### Flags the hub knows by name

| Flag | Severity | Shown as |
|---|---|---|
| `missing:<name>` | fault | The peripheral or sensor isn't there |
| `error:<name>` | fault | That driver (or `collect`) crashed |
| `driver:<name>` | fault | The profile names a driver file that doesn't exist |
| `switch_mismatch` | fault | switch did not take the desired state |
| `still_running` | fault | still producing while switched off |
| `output_full` | warning | output buffer full |
| `no_input` | warning | input empty |
| `no_power` | warning | out of power |
| `export_blocked` | warning | ME is not accepting output |
| `me_offline` / `me_error` | warning | ME bridge offline / ME import errors |
| `cannot_switch` | warning | no switch configured, cannot turn off |
| `transfer_blocked` | warning | destination tank is not accepting fluid |
| anything else | warning | the flag name itself |
