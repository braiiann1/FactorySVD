-- FactorySVD · testfactory.lua
-- Crea una fábrica de prueba mínima (solo ensambladores con receta, sin energía ni cintas)
-- para poder probar la exportación. Se invoca a mano con /factorysvd-testfactory.

local M = {}

local LAYOUT = {  -- receta, nº de ensambladores
  { "iron-gear-wheel", 2 },
  { "copper-cable", 3 },
  { "electronic-circuit", 4 },
}

function M.build(surface, force, origin)
  local created, failed = 0, 0
  for row, spec in ipairs(LAYOUT) do
    for col = 1, spec[2] do
      local pos = { x = origin.x + col * 4, y = origin.y + row * 4 }
      local e = surface.create_entity{ name = "assembling-machine-2", position = pos, force = force }
      if e then
        local ok = pcall(function() e.set_recipe(spec[1]) end)
        if ok then created = created + 1 else failed = failed + 1 end
      else
        failed = failed + 1
      end
    end
  end
  return created, failed
end

return M
