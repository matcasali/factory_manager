return {
  extends = "default",
  discover = false,
  switch = {driver = "redstone", relay = "redstone_relay_1", sides = {"front"}, signal_when = "on"},
  sensors = {
    loot = { driver = "me_import", from = "actuallyadditions:phantom_itemface_2" },
    liquids = { driver = "me_import", fluid_from = "basicFluidTank_1" },
  },
}