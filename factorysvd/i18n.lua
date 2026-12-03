-- FactorySVD · i18n.lua
-- Helpers para construir LocalisedStrings de Factorio.
-- Los textos viven en locale/en/locale.cfg (principal y fallback) y locale/es/locale.cfg.
-- El análisis guarda LocalisedStrings (tablas {"factorysvd.clave", args...}) que son
-- serializables en `storage` y se resuelven con el idioma de cada jugador al dibujar.
--
-- Ventaja del sistema nativo: si una clave falta en el idioma del jugador, Factorio
-- usa automáticamente el inglés; funciona por jugador y en multijugador.

local M = {}

--- LocalisedString para una clave del mod. Los argumentos rellenan __1__, __2__, ...
--- Los argumentos pueden ser texto, números u otras LocalisedStrings.
--- Internamente la clave usa puntos (gui.title) y se convierte a guiones (gui-title),
--- porque Factorio separa categoría y clave por el primer punto: `factorysvd.gui-title`.
function M.s(key, ...)
  local t = { "factorysvd." .. key:gsub("%.", "-") }
  for i = 1, select("#", ...) do t[#t + 1] = select(i, ...) end
  return t
end

--- Concatena LocalisedStrings con un separador. `{"", a, b, ...}` es la forma
--- nativa de Factorio de unir cadenas ya localizadas.
function M.join(sep, list)
  local t = { "" }
  for i, v in ipairs(list) do
    if i > 1 then t[#t + 1] = sep end
    t[#t + 1] = v
  end
  return t
end

--- Devuelve un valor listo para `caption`: las tablas (LocalisedString) se dejan
--- tal cual; nil se convierte en cadena vacía y los números en texto.
function M.d(x)
  if x == nil then return "" end
  if type(x) == "table" then return x end
  return tostring(x)
end

local STATE_KEYS = {
  working = true, item_ingredient_shortage = true, fluid_ingredient_shortage = true,
  no_ingredients = true, full_output = true, no_power = true, low_power = true,
  no_fuel = true, disabled_by_control_behavior = true, marked_for_deconstruction = true,
}

--- Nombre legible de un estado de máquina; si es desconocido, se muestra tal cual.
function M.state(state)
  if STATE_KEYS[state] then return M.s("state." .. state) end
  return tostring(state)
end

local CAUSE_KEYS = {
  externo = true, energia = true, capacidad = true, transporte = true,
  logistica = true, consecuencia = true, parcial = true,
}

--- Descripción legible de una causa raíz; si es desconocida, se muestra tal cual.
function M.cause(kind)
  if CAUSE_KEYS[kind] then return M.s("cause." .. kind) end
  return tostring(kind)
end

return M
