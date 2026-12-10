-- Default agent profile. Every other profile extends this one (directly or via a
-- group profile), and overrides only what it needs.
--
-- Profile lookup for a computer labelled "metals/ore/crusher":
--   profiles/metals/ore/crusher.lua -> profiles/metals/ore/_group.lua
--   -> profiles/metals/_group.lua -> profiles/default.lua
--
-- Merge rules: scalar keys replace; plain tables deep-merge; each entry of
-- `sensors` and the `switch` value replace wholesale; `false` removes an entry.
return {
  report_interval = 5,   -- seconds; the hub's WELCOME may override it
  priority = 50,         -- load shedding: lower numbers are shed first; >= 100 never shed
  default_on = true,     -- desired state before the hub has ever spoken to us
  active_window = 60,    -- seconds of no activity before "running" becomes "idle"

  -- Auto-discovery: attach peripherals to the computer's wired network and they show up.
  discover = true,
  discover_buffers = { "barrel" },     -- with an ME Bridge present, barrels are metered output buffers
  discover_inventories = { "chest" },  -- chests are watched for fill level only

  -- Named sensors, added to (and taking precedence over) whatever discovery finds.
  -- e.g. output = { driver = "me_import", from = "minecraft:barrel_3" }
  sensors = {},

  -- Actuator. "auto" picks, in order: Redstone Relays, Mekanism machines with
  -- redstone control, else the computer's free sides (signal = stop).
  -- Set false for a monitor-only agent; or a table/list of actuator configs.
  switch = { driver = "auto" },

  produces = nil,  -- optional list of item ids, so stock rules can find us before we ever produce
  primary = nil,   -- counter key for the sparkline; default = busiest item/fluid counter

  screen = true,   -- draw the local status screen on an attached monitor

  -- Optional hook, called after all drivers have read:
  -- collect = function(ctx, report) ... end
  -- report.counters / gauges / flags can be edited; set report.state to override.
}
