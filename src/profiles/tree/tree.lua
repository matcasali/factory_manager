return {
  extends = "default",
  discover = false,
  switch = {driver = "redstone", relay = "redstone_relay_4", sides = {"front"}},
  sensors = {
    loot = { driver = "me_import", from = "sophisticatedstorage:barrel_2" },
    sludge = { driver = "me_import", fluid_from = "basicFluidTank_0" },
    power = { driver = "energy_detector", detector = "energy_detector_1" }
  },
}