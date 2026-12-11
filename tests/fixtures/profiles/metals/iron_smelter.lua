-- Example custom profile for the computer labelled "metals/iron_smelter".
-- Output: counted by me_import from one specific barrel.
-- Switch: power_gate on the Energy Detector feeding the factory (limit 0 = off).
-- Replace the peripheral names with the ones `peripherals` prints on that computer.
return {
  extends = "default",
  priority = 30,                         -- shed before priority-50 factories
  produces = { "minecraft:iron_ingot" }, -- lets the iron stock rule find this factory immediately
  primary = "item:minecraft:iron_ingot",

  discover = false,                      -- don't add other barrels/chests/detectors on this network

  sensors = {
    output = {
      driver = "me_import",
      from = "minecraft:barrel_0",
      bridge = "auto",
      items = { "minecraft:iron_ingot", "minecraft:iron_nugget" },
    },
    power = { driver = "energy_detector", detector = "energy_detector_0", counter = "fe:out" },
  },

  switch = { driver = "power_gate", detector = "energy_detector_0" },

  -- Custom maths: report FE per ingot and call it a fault if power flows but nothing comes out.
  collect = function(ctx, report)
    local ingots = report.counters["item:minecraft:iron_ingot"] or 0
    local fe = report.counters["fe:out"] or 0
    if ingots > 0 then report.gauges.fe_per_ingot = fe / ingots end
    if report.desired and (report.gauges.fe_out_rate or 0) > 0 and not report.active_recent then
      report.flags.no_output_with_power = true
    end
  end,
}
