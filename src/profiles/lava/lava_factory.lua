return {
  extends = "default",
  discover = false,
  switch = {driver = "redstone", relay = "redstone_relay_6", sides = {"front"} },
  sensors = {
    lava = { driver = "me_import", fluid_from = "eliteFluidTank_0" },
    blaze_rods = { driver = "feeder", from = "me", to = "functionalstorage:oak_1_0", items = { ["minecraft:blaze_rod"] = 128 } },
    power = { driver = "energy_detector", detector = "energy_detector_3" },
  },
}