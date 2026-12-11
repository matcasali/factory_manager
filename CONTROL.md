# Control screen and factory switches

This guide assumes the hub is running and you have its installer floppy ([SETUP.md](SETUP.md) section 1).

- **Part A** sets up the touch screen: the monitor wall that shows every factory and lets you turn
  factories on and off.
- **Part B** sets up the **switch** on each factory: what the factory's computer actually does to stop
  and start the machines.

How the two fit together: a tap on the screen sends a command to the hub. The hub works out whether
each factory should be on, then tells that factory's computer. The computer works its switch, reads
back what happened and reports to the hub. The screen shows both "want" and "actual".

---

## Part A: the control screen

### A1. Choose where it runs

| Option | When to use it |
|---|---|
| **On the hub** (recommended to start) | The wall sits next to the hub. No extra computer and no extra chunk to keep loaded. |
| **On its own computer** | The wall is somewhere else, for example in your base while the hub sits in a hidden room. It talks to the hub over its ender modem. |

Either way, protect the wall with a claim. **Anyone who can right-click the monitor can switch
factories**, and the computer behind it stores the network secret. Get a friend who isn't on your
team to try tapping it. If the tap reaches the screen, block interaction isn't protected.

### A2. Build the wall

- Use **advanced monitors** (grey ones don't support touch or colours). Any size from about
  4 x 3 works. **8 wide x 6 tall** is a good size.
- The text size is picked automatically: the largest that still fits at least 60 x 24 characters.
  An 8 x 6 wall gets text scale 1 (82 x 40 characters, three tile columns). A bigger wall gets
  bigger text, not more tiles. You can override it in the settings (A4).
- The POWER, STOCK and EVENTS pages are big **tabs** under the header. On a very wide wall
  (120+ characters, roughly 12+ blocks at scale 1) they become a side panel instead.
- When there are more factories than fit, the tiles spread over several pages that rotate every
  20 s.
- Place the monitors so they merge into one screen. If a block shows its own separate screen,
  break it and place it again.
- Connect the wall to the computer:
  - **Directly:** a monitor touching the computer.
  - **Through a wired modem:** a wired modem on the computer and one on any monitor block of the
    wall, joined by networking cable. Right-click each modem so it turns red. If the computer sees more
    than one monitor, name the right one in the settings (A4).

### A3. Turn it on

**On the hub:**

1. At the `hub>` prompt, hold **Ctrl+T** until the shell prompt appears. That takes two presses:
   one stops the hub, one stops its restart loop.
2. Run `edit /fm/hub_settings.lua` and set:
   ```lua
   embed = { dashboard = true, chatbox = false, signs = false, hud = false },
   ```
3. Press Ctrl to open the menu, then choose Save and Exit.
4. Run `reboot`.

**On its own computer** (any computer with an ender modem; an advanced computer is best):

1. Put the hub's floppy in a disk drive next to the computer.
2. Run `disk/install view dashboard`.
3. Take the floppy back and keep it safe.

The computer reboots, downloads the dashboard from the hub and starts drawing. If the header says
**HUB NOT RESPONDING**, check:
- The hub is running.
- Both computers have **ender** modems (wireless ones have limited range).
- The view was installed from the current floppy. If you re-created the hub, it has a new secret.

### A4. Screen settings (optional)

Create `/fm/view_settings.lua` on the computer that runs the screen (the hub, if embedded):

```lua
return {
  dashboard = {
    monitor = "auto",     -- or a name from `peripherals`, e.g. "monitor_3"
    scale = "auto",       -- or a fixed text scale: 0.5 (tiny) .. 5 (huge), in steps of 0.5
    min_cols = 60,        -- "auto" picks the largest scale that leaves at least this many columns
    min_rows = 24,        -- ... and this many rows
    tile_w = 24,          -- tile width in characters
    side_w = 44,          -- side panel width
    side_min_w = 120,     -- narrower screens show tabs instead of the side panel
    side_rotate = 15,     -- seconds per side-panel page
    page_rotate = 20,     -- seconds per page when factories don't fit (paused 30 s after a tap)
    detail_timeout = 90,  -- detail pages and tabs return to the overview after this many idle seconds
  },
}
```

Then `reboot` that computer. If the text is too small, lower `min_cols` (e.g. 45) or set `scale`
directly.

### A5. Reading the screen

**Header (top 3 rows)**
- Row 1: online count, number of FAULT and WARN factories, the clock, and the page number
  (tap it to flip pages).
- Row 2: stored power as a bar and percentage, the trend in FE/t, and "full in" / "empty in". It
  also shows `SHEDDING prio <= N` while load shedding is active, and `MASTER OFF`.
- Row 3: the top outputs of the last hour. After a tap it shows the command's result for 6 s.

Anything that doesn't fit on a header row is left out. The POWER tab has all of it.

**Tabs** (3 rows tall): FACTORIES (the tiles), POWER (stored power, trend, shedding, ME energy and
ME power use, top consumers with the ME system as one of them), STOCK (each stock rule with a fill bar and MAKE / HOLD), EVENTS (newest first). Long
lines wrap. When a list is longer than the screen, its bottom row turns into `< PREV  1/3  NEXT >`:
tap the left or right half.

ME power is shown in FE like everything else. The ME Bridge reports AE, and the hub multiplies
it by `power.ae_to_fe` in `/fm/hub_settings.lua` (default 2, AE2's own rate: `PowerRatios.ForgeEnergy
= 0.5` in `config/ae2/common.json` means 1 AE = 2 FE). Change it only if that config differs.

**Group rows** (e.g. `[-] MOB  3/4 run  xp (mB) 1.2k/m  400 FE/t  [ ON ]`): one per label group.
Labels `metals/iron_smelter` and `metals/gold_line` both fall under `METALS`. Groups nest: with
`mob/blaze` and `mob/dreadful/fire`, `DREADFUL` is drawn inside `MOB`, indented, below MOB's own
factories. A group row shows totals for everything below it: how many are running, faults and
warnings, then figures measured for the group itself (blue), the main output and power use. Groups
with nothing to show are just their name and count. See "Group figures" in [PROFILES.md](PROFILES.md)
for how to measure something for a whole group.

**Tiles** (one per factory, 4 rows each):
- Row 1: status dot, name, and the reason the factory is not running (see below).
- Rows 2-3: a sparkline of the last hour's main output.
- Row 4: the current rate, or the first alert.

A healthy tile is dim on purpose: anything bright red or amber needs a look.

| Tag on the tile | Meaning |
|---|---|
| *(none)* | Running |
| `OFF` | You switched this factory off |
| `GROUP OFF` / `MASTER` | A group above it, or everything, is switched off |
| `STOCK OK` | A stock rule is holding it: there is enough in ME |
| `SHED` | Load shedding paused it because stored power is low |
| `IDLE` | Switched on, but nothing has been produced for a minute |
| `FAULT` | Something is wrong. The first alert is shown on row 4 (e.g. `still_running`, `switch_mismatch`, `missing:...`) |
| `STALE` / `OFFLINE` | No report for 15 s / 60 s (chunk unloaded, computer broken, no modem) |

### A6. Touch controls

| Tap | Does |
|---|---|
| A tile | Opens that factory's detail page |
| A group row's name | Opens the group page |
| `[-]` / `[+]` at the start of a group row | Folds / unfolds the group (only its row stays) |
| The `ON` / `OFF` chip at the end of a group row | Switches the whole group off or on |
| A tab | Shows that page. Returns to FACTORIES after 90 s without a tap |
| Bottom row `< PREV  n/m  NEXT >` | Left half: previous page of that list; right half: next |
| The page number (header, right) | Next page |
| Detail page: **TURN ON / TURN OFF** | Switches that one factory |
| Detail page: **REBOOT** | Reboots the factory's computer (useful after you rewire it) |
| Detail page: **< BACK** or anywhere in the header | Back to the overview (or the group page you came from) |
| Group page: **TURN ON / TURN OFF** | Switches the group (factories you switched off one by one stay off) |
| Group page: **ALL ON** | Switches the group on and clears the individual OFF switches below it |
| Group page: a member row | Opens that subgroup or factory |

The group page shows the group's counts, a last-hour graph of its main output, TOTALS (every
counter as the current rate and last-hour total; blue rows are measured for the group itself),
the group's own gauges, and MEMBERS (subgroups first, then factories).

The detail page shows:
- `want ON/OFF (reason)` next to `actual ON/OFF`. They turn red when they disagree.
- A large last-hour graph.
- Every output and input, as the current rate and the last-hour total.
- Gauges (energy and so on), alerts and flags, and the stock rules that apply to the factory.

### A7. How switches combine (why a factory won't turn on)

A factory runs only if **all** of these allow it:

```
master on  AND  every group above it is on  AND  its own switch is on
           AND  no stock rule is holding it  AND  load shedding isn't pausing it
```

- Turning a group back on doesn't override a factory you switched off individually. To clear those
  too, use `modules metals on all` (hub prompt, pocket or chat).
- The detail page's `want OFF (...)` says which of these is blocking: `master`, `group:metals`,
  `manual` (switched off individually), `rule` or `shed`.

---

## Part B: factory switches

### B1. Which switch method to use

| Your machines... | Use | Needs a profile? |
|---|---|---|
| Stop on a redstone signal: most Create contraptions behind a **Clutch**, many machines whose redstone mode is set to "stop when powered" | **Redstone Relay** or the computer's own sides | No |
| Run only *with* a signal | Redstone, with `signal_when = "on"` | Yes |
| Are Mekanism machines | Mekanism redstone mode, set over the wired network | No for "all on the network"; yes to pick specific ones |
| Run on FE and have no useful redstone control | **power_gate**: an Energy Detector in the power line, with its limit set to 0 | Yes |
| Shouldn't be switched at all | `switch = false` (monitoring only) | Yes |

**If the profile says nothing**, the default (`switch = { driver = "auto" }`) picks the first match:
1. Redstone Relays on the computer's network: every relay, all 6 sides, gives a signal = **stop**.
2. Otherwise, Mekanism blocks with redstone control: all of them, set to DISABLED = run and
   HIGH = stop.
3. Otherwise, the computer's **free sides** (sides with no peripheral on them): signal = stop.

Watch out for step 2. "All Mekanism blocks with redstone control" can include energy cubes, tanks
and other blocks you didn't mean to switch. If anything Mekanism that shouldn't be switched sits on
the factory's wired network, use an explicit list (B4.4).

### B2. Find the peripheral names

On the factory computer:

```
peripherals
```

It lists names such as `redstone_relay_0`, `energy_detector_0`, `mekanism:enrichment_chamber_1` and
`minecraft:barrel_0`. A block only gets a name once the wired modem on it is **right-clicked (red)**.
Profiles use these names.

### B3. Test the hardware by hand first

Run these in the `lua` prompt on the factory computer (type `lua`; `exit()` leaves it). They also
confirm the APIs I couldn't check offline. If a call errors or returns something different,
tell me what it printed.

**Redstone Relay**
```lua
peripheral.call("redstone_relay_0", "setAnalogOutput", "top", 15)   -- machine should stop
peripheral.call("redstone_relay_0", "getAnalogOutput", "top")       -- should print 15
peripheral.call("redstone_relay_0", "setAnalogOutput", "top", 0)    -- machine should start
```

**Computer side**
```lua
redstone.setAnalogOutput("back", 15)   -- stop?
redstone.setAnalogOutput("back", 0)    -- start?
```

**Energy Detector (power_gate)**
```lua
peripheral.call("energy_detector_0", "getTransferRateLimit")        -- note this number
peripheral.call("energy_detector_0", "setTransferRateLimit", 0)     -- power should stop
peripheral.call("energy_detector_0", "setTransferRateLimit", <the number you noted>)
```

**Mekanism**
```lua
peripheral.call("mekanism:enrichment_chamber_0", "getRedstoneMode")  -- expect "DISABLED"
peripheral.call("mekanism:enrichment_chamber_0", "setRedstoneMode", "HIGH")      -- should stop
peripheral.call("mekanism:enrichment_chamber_0", "setRedstoneMode", "DISABLED")  -- should run
```
If `getRedstoneMode` prints a different word (e.g. `IGNORED`), use that word as `on_mode` in the
profile (B4.4).

### B4. Write the profile

[PROFILES.md](PROFILES.md) explains profiles in full (merging, sensors, the `collect` hook, writing
drivers). This section covers only the switch.

A profile is a file named after the computer's label. The label `metals/iron_smelter` uses
`profiles/metals/iron_smelter.lua`. A file `profiles/metals/_group.lua` applies to every factory in
`metals/` that doesn't have its own file. Each profile only lists what differs from the default.

**Where to put it (no GitHub):**

- **On your PC (permanent).**
  1. Create the file under `src/profiles/`.
  2. Run `python tools/bundle.py`.
  3. Load the new bundle on the hub: hold Ctrl+T twice, run `import`, drag the file in, answer
     `yes` to overwrite, then run `fm_bundle`.
- **In game (quick test).**
  1. On the hub, hold Ctrl+T twice to get a shell.
  2. Run `mkdir /fm/code/profiles/metals` (only if that folder doesn't exist yet).
  3. Run `edit /fm/code/profiles/metals/iron_smelter.lua`, write the profile and save.
  4. Run `reboot`. When the hub comes back, its agents see a new code version and download it.

  The next bundle install replaces `/fm/code`, so copy anything you want to keep into `src/profiles/`
  on your PC.

Examples, one file each:

**B4.1 Relay on one side only, for a machine that pauses on a signal**
```lua
return {
  extends = "default",
  switch = { driver = "redstone", relay = "redstone_relay_0", sides = { "front" } },
}
```

**B4.2 Machine that runs only with a signal, from the computer's back side**
```lua
return {
  extends = "default",
  switch = { driver = "redstone", sides = { "back" }, signal_when = "on" },
}
```

**B4.3 Cut FE with an Energy Detector** (works for anything that runs on FE)
```lua
return {
  extends = "default",
  switch = { driver = "power_gate", detector = "energy_detector_0", on_limit = 100000 },
}
```
- Put the Energy Detector **between the power source and the machines**. All of the factory's power
  must flow through it.
- `on_limit` is the FE/t limit set when the factory turns on. If you leave it out, the agent reads
  the detector's current limit at first start and saves it. That only works if the limit isn't 0 at
  that moment, so setting `on_limit` explicitly is safer.
- Machines keep running on their internal buffers for a few seconds after the power is cut. That's
  normal, and why the switch-off check waits 30 s.

**B4.4 Specific Mekanism machines** (anything else on the network is left alone)
```lua
return {
  extends = "default",
  switch = {
    driver = "mek_redstone_mode",
    machines = { "mekanism:enrichment_chamber_0", "mekanism:crusher_0" },
    on_mode = "DISABLED", off_mode = "HIGH",
  },
}
```
No real redstone signal may reach these machines: in HIGH mode a signal makes them run.

**B4.5 Two switches together** (e.g. cut power *and* stop a Create clutch)
```lua
return {
  extends = "default",
  switch = {
    { driver = "power_gate", detector = "energy_detector_0", on_limit = 100000 },
    { driver = "redstone", relay = "redstone_relay_0", sides = { "top" } },
  },
}
```
Both are set together. The factory only counts as "actually ON/OFF" when both agree.

**B4.6 Monitoring only** (e.g. a power plant that should never be switched)
```lua
return { extends = "default", switch = false, priority = 100 }
```
`priority = 100` also keeps load shedding from ever picking it.

**B4.7 One switch method for a whole group**: `profiles/metals/_group.lua`
```lua
return {
  extends = "default",
  switch = { driver = "power_gate", detector = "auto" },
}
```
`"auto"` uses the first Energy Detector on each factory's own network.

### B5. Check that it works

1. On the hub (or the pocket computer, or chat), run `modules metals/iron_smelter off`.
2. On the screen, open the factory's detail page. Within one report (5 s) it should read
   `want OFF (manual)   actual OFF`, and the machines should stop.
3. Wait about a minute and make sure no new output appears.
4. Run `modules metals/iron_smelter on`. It should read `actual ON`, and output should resume.

| What you see | What it means | Fix |
|---|---|---|
| `still_running` fault, 30 s+ after switching off | The switch was applied, but output keeps arriving | Wrong side, wrong relay, or the machine ignores that signal. Re-test by hand (B3), or switch `signal_when`. |
| `switch_mismatch` | The block doesn't report the state that was set | Mekanism mode names differ (see B3), or the detector/relay is unloaded. |
| `missing:switch:1` (or `missing:<name>`) | A peripheral named in the profile isn't on the network | Check `peripherals` and the wired modems (red?). Then tap REBOOT on the detail page. |
| `actual ?` | No switch, or the switches disagree with each other | Expected with `switch = false`. Otherwise check each switch by hand. |
| Turns itself back on after you switched it off | Nothing in the system does that | Look for a second redstone source, another player's setup, or a machine's own redstone setting. |

The factory computer's own monitor (if it has one) and its terminal also show the agent's log, and
errors are kept in `/fm/log.txt` on that computer.

### B6. Priorities and stock rules (after switching works)

Once a factory switches reliably, the hub can switch it for you:

- `modules metals/iron_smelter priority 30`: lower numbers are paused first when stored power gets
  low. Shedding starts below 20% and fully recovers above 50%. A priority of 100 or more is never
  paused.
- `rules add minecraft:iron_ingot 50k 100k`: the iron factories stop when ME has 100k iron ingots
  and restart below 50k. The hub finds the factories that make an item from what they produced, or
  from `produces = { ... }` in their profile.
