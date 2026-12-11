return {
  extends = "default",
  discover = false,
  switch = {driver = "redstone", relay = "redstone_relay_7", sides = {"front"} },
  sensors = {
    lava = { driver = "feeder", from = "me", to = "eliteFluidTank_1", fluids = { ["minecraft:lava"] = 16000 } },
    power = { driver = "energy_detector", detector = "energy_detector_5", counter = "fe:in" },
  },
}