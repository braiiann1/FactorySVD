-- FactorySVD · settings.lua: ajustes del mod (por partida, modificables en juego).
data:extend({
  {
    type = "int-setting",
    name = "factorysvd-auto-minutes",
    setting_type = "runtime-global",
    default_value = 5,
    minimum_value = 0,
    maximum_value = 120,
    order = "a",
  },
  {
    type = "bool-setting",
    name = "factorysvd-write-export",
    setting_type = "runtime-global",
    default_value = false,
    order = "b",
  },
})
