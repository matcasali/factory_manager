return {
  extends = "default",
  discover = false,
  switch = {driver = "redstone", relay = "redstone_relay_3", sides = {"front"}, signal_when = "on"},
  sensors = {
    loot = { driver = "me_import", from = "sophisticatedstorage:barrel_1", items = { "minecraft:blaze_*", "reliquary:molten_core", "supplementaries:ash" } },
  },
}