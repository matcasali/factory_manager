-- Hub settings. On first start the hub copies this to /fm/hub_settings.lua;
-- edit that copy (it survives `update`), then reboot the hub.
return {
  -- GitHub source for `update`. Public repo, or set token for a private one.
  github = { repo = "your-name/your-repo", branch = "main", path = "src/", token = nil },

  report_interval = nil,   -- seconds; nil = each profile decides (default 5)
  view_interval = 5,       -- seconds between STATE snapshots to views
  stale_after = 3,         -- missed reports before "stale"
  offline_after = 12,      -- missed reports before "offline"

  -- Stored power for the header and load shedding: the sum of energy/energy_max
  -- gauges of online modules in this label group (e.g. "power/cells_main"), or the ME
  -- system's own store with use_me = true. ae_to_fe: FE per AE, used to show ME power
  -- in FE (AE2 default: 2, from PowerRatios.ForgeEnergy = 0.5 in config/ae2/common.json).
  power = { group = "power", use_me = false, ae_to_fe = 2 },

  -- Load shedding: below `low` (fraction of stored power) shed one priority tier
  -- every `step` seconds, lowest priority first; above `high`, restore one tier
  -- per step. Modules with priority >= 100 and the power group are never shed.
  shed = { enabled = true, low = 0.20, high = 0.50, step = 60 },

  rules_interval = 30,     -- seconds between ME stock checks for rules

  health = {
    no_output_min = 10,    -- minutes switched on with no output -> warning
    low_rate_frac = 0.25,  -- 10-minute rate below this fraction of the usual rate -> warning
    min_runtime_min = 30,  -- don't judge rates of modules switched on less than this long ago
  },

  -- Views to run inside the hub process (monitor wall next to the hub, etc.).
  embed = { dashboard = false, chatbox = false, signs = false, hud = false },

  me_bridge = "auto",      -- hub's own ME Bridge for rules and base-wide stock (nil to disable)
}
