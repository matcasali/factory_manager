return {
  extends = "default",
  discover = false,
  switch = {driver = "redstone", relay = "redstone_relay_2", sides = {"front"}},
  sensors = {
    loot = { driver = "me_import", from = "sophisticatedstorage:barrel_1", exclude = { "minecraft:blaze_*", "reliquary:molten_core", "supplementaries:ash" } },
    power = { driver = "energy_detector", detector = "energy_detector_0", group = "mob" },
    XP = { driver = "fluid_transfer", from = "mob_grinding_utils:tank_0", to = "enderstorage:ender_tank_0", group = "mob/dreadful" },
  },
}