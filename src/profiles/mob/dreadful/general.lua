return {
  extends = "default",
  discover = false,
  switch = {driver = "redstone", relay = "redstone_relay_2", sides = {"front"}},
  sensors = {
    loot = { driver = "me_import", from = "sophisticatedstorage:barrel_1", exclude = { "minecraft:blaze_*", "reliquary:molten_core", "supplementaries:ash" } },
  },
}