-- FactorySVD · export.lua  (Factorio 2.1)
-- Recolecta máquinas con receta, ingredientes faltantes, cofres y estadísticas, y los escribe como JSON en
-- <user data>/script-output/factorysvd/export.json (helpers.write_file). Esquema: docs/DATA_EXCHANGE.md.
-- La recolección es un TRABAJO repartido en ticks (begin / step / finish) para no bloquear el juego;
-- M.run lo hace de una vez (comando manual). SIN lógica matemática: el SVD y la optimización viven en Python.

local M = {}

local SCHEMA_VERSION = 1
local EXPORT_FILE = "factorysvd/export.json"
local HISTORY_MAX = 120   -- muestras conservadas (con periodo de 30 s => 1 hora)
local SHORTAGE = { item_ingredient_shortage = true, fluid_ingredient_shortage = true, no_ingredients = true }
local BLOCKED = { full_output = true }
local ENERGY = { no_power = true, low_power = true, no_fuel = true }
local MACHINE_TYPES = { "assembling-machine", "furnace" }
local CHEST_TYPES = { "container", "logistic-container" }

local STATUS_NAMES = {}
for name, id in pairs(defines.entity_status) do STATUS_NAMES[id] = name end

local function expected_amount(p)
  local base = p.amount
  if base == nil then base = ((p.amount_min or 0) + (p.amount_max or 0)) / 2 end
  return base * (p.probability or 1)
end

local function pack_recipe(recipe, cache)
  local c = cache[recipe.name]
  if c then return c end
  local ingredients, products = {}, {}
  for _, ing in pairs(recipe.ingredients) do
    ingredients[#ingredients + 1] = { type = ing.type, name = ing.name, amount = ing.amount }
  end
  for _, p in pairs(recipe.products) do
    products[#products + 1] = {
      type = p.type, name = p.name,
      amount = expected_amount(p),
      ignored = (p.catalyst_amount or p.ignored_by_productivity or 0) * (p.probability or 1),
    }
  end
  c = { energy = recipe.energy, ingredients = ingredients, products = products }
  cache[recipe.name] = c
  return c
end

-- Nombre de receta a partir de lo que devuelve previous_recipe. En 2.1 puede ser
-- un nombre, un LuaRecipe o un par { name = <prototipo de receta>, quality = <prototipo> }.
local function recipe_name(pr)
  if type(pr) == "string" then return pr end
  local name = pr.name
  if type(name) == "string" then return name end
  if name then return name.name end
  return nil
end

-- Receta de una máquina; en hornos ociosos usa previous_recipe. Tolera que sea LuaRecipe o nombre.
local function machine_recipe(e, force)
  local recipe = e.get_recipe()
  if recipe then return recipe, false end
  if e.type == "furnace" then
    local pr = e.previous_recipe
    if pr then
      local name = recipe_name(pr)
      if name then return force.recipes[name], true end
    end
  end
  return nil, false
end

local function input_inventory(e)
  -- En 2.0 hornos y ensambladores comparten el inventario de entrada de crafteo.
  return e.get_inventory(defines.inventory.crafter_input)
end

-- Ingredientes que NO están disponibles ahora mismo en la máquina ("nombre" o "fluid:nombre").
local function missing_ingredients(e, recipe)
  local inv = input_inventory(e)
  local missing = {}
  for _, ing in pairs(recipe.ingredients) do
    if ing.type == "fluid" then
      local ok = false
      for i = 1, e.fluids_count do
        local f = e.get_fluid(i)
        if f and f.name == ing.name and f.amount >= ing.amount then ok = true; break end
      end
      if not ok then missing[#missing + 1] = "fluid:" .. ing.name end
    else
      local have = inv and inv.get_item_count(ing.name) or 0
      if have < ing.amount then missing[#missing + 1] = ing.name end
    end
  end
  return missing
end

local function add_chest(groups, e)
  local g = groups[e.name]
  if not g then
    g = { count = 0, slots = 0, empty_slots = 0, contents = {}, requests = {} }
    groups[e.name] = g
  end
  g.count = g.count + 1
  local inv = e.get_inventory(defines.inventory.chest)
  if inv then
    g.slots = g.slots + #inv
    g.empty_slots = g.empty_slots + inv.count_empty_stacks()
    -- 2.1 devuelve una lista de { name, quality, count }; versiones anteriores, un diccionario.
    for k, v in pairs(inv.get_contents()) do
      local name, count
      if type(k) == "string" then
        name, count = k, v
      elseif type(v) == "table" then
        name, count = v.name, v.count
      end
      if name and type(count) == "number" then
        g.contents[name] = (g.contents[name] or 0) + count
      end
    end
  end
  if e.type == "logistic-container" then
    -- En 2.0 las peticiones viven en el punto logístico, no en ranuras numeradas.
    local ok, point = pcall(function()
      return e.get_logistic_point(defines.logistic_member_index.logistic_container)
    end)
    if ok and point and point.valid then
      local function add_request(slot)
        local name, count
        if slot.name then
          -- Formato compilado (puntos sin secciones).
          name, count = slot.name, slot.count
        elseif slot.value then
          -- Formato de sección: value es un SignalID y min/max son cantidades.
          name, count = slot.value.name, slot.min or slot.max
        end
        if name and count then g.requests[name] = (g.requests[name] or 0) + count end
      end
      if point.filters then
        -- Formato compilado: ya incluye las peticiones de todas las secciones.
        for _, slot in pairs(point.filters) do add_request(slot) end
      else
        for _, section in pairs(point.sections or {}) do
          if section.valid then
            for _, slot in pairs(section.filters or {}) do add_request(slot) end
          end
        end
      end
    end
  end
end

local function take_stats(force, surface)
  -- En Factorio, "input" = lo producido que entra a la red; "output" = lo consumido.
  -- Desde 2.0 las estadísticas de producción son por superficie.
  local s = force.get_item_production_statistics(surface)
  local inp, out = {}, {}
  for k, v in pairs(s.input_counts) do inp[k] = v end
  for k, v in pairs(s.output_counts) do out[k] = v end
  return { tick = game.tick, input_counts = inp, output_counts = out }
end

--- Muestreo periódico (control.lua): copia barata de los contadores acumulados; no recorre entidades.
function M.sample_history(force, surface)
  storage.history = storage.history or {}
  local h = storage.history
  h[#h + 1] = take_stats(force, surface)
  while #h > HISTORY_MAX do table.remove(h, 1) end
end

local function write_json(tbl)
  local json = helpers.table_to_json(tbl)
  if game.is_multiplayer() then
    helpers.write_file(EXPORT_FILE, json, false, 0)   -- 0 = solo el servidor escribe
  else
    helpers.write_file(EXPORT_FILE, json, false)      -- con for_player=0 en un jugador no se crea el fichero
  end
end

local function process_machine(job, e, force)
  local recipe, was_previous = machine_recipe(e, force)
  if not recipe then
    job.no_recipe = job.no_recipe + 1
    return
  end
  if was_previous then job.from_previous = job.from_previous + 1 end
  local packed = pack_recipe(recipe, job.cache)
  local status = STATUS_NAMES[e.status] or "unknown"
  job.machines[#job.machines + 1] = {
    unit_number = e.unit_number,
    entity = e.name,
    recipe = recipe.name,
    energy = packed.energy,
    crafting_speed = e.crafting_speed,
    productivity_bonus = e.productivity_bonus,
    status = status,
    ingredients = packed.ingredients,
    products = packed.products,
    missing = (SHORTAGE[status] and missing_ingredients(e, recipe)) or nil,
  }
end

-- ---------------------------------------------------------------- trabajo repartido en ticks
--- Crea un trabajo de recolección (se guarda en `storage`: sobrevive a guardar/cargar).
function M.begin(surface, force)
  return {
    surface_index = surface.index, force_index = force.index,
    mq = surface.find_entities_filtered{ type = MACHINE_TYPES, force = force },
    cq = surface.find_entities_filtered{ type = CHEST_TYPES, force = force },
    mi = 0, ci = 0,
    machines = {}, groups = {}, cache = {}, no_recipe = 0, from_previous = 0,
    started = game.tick,
  }
end

--- Fracción completada, 0..1.
function M.progress(job)
  local total = #job.mq + #job.cq
  if total == 0 then return 1 end
  return (job.mi + job.ci) / total
end

--- Procesa hasta `budget` entidades. Devuelve true cuando ha terminado.
function M.step(job, budget)
  local force = game.forces[job.force_index]
  local n = 0
  while job.mi < #job.mq and n < budget do
    job.mi = job.mi + 1
    n = n + 1
    local e = job.mq[job.mi]
    if e and e.valid then process_machine(job, e, force) end
  end
  while job.mi >= #job.mq and job.ci < #job.cq and n < budget do
    job.ci = job.ci + 1
    n = n + 1
    local e = job.cq[job.ci]
    if e and e.valid then add_chest(job.groups, e) end
  end
  return job.mi >= #job.mq and job.ci >= #job.cq
end

-- Top-n de una tabla nombre->valor, como lista ordenada de {nombre, valor}.
local function top(tbl, n)
  local arr = {}
  for name, v in pairs(tbl) do arr[#arr + 1] = { name, v } end
  table.sort(arr, function(a, b) return a[2] > b[2] end)
  while #arr > n do arr[#arr] = nil end
  return arr
end

-- Tasas (ud/s) entre la muestra más reciente y una de hace >= 60 s (o la más antigua disponible).
local function recent_rates()
  local h = storage.history
  if not h or #h < 2 then return nil end
  local last, first = h[#h], h[1]
  for i = #h - 1, 1, -1 do
    if (last.tick - h[i].tick) >= 3600 then first = h[i]; break end
  end
  local dt = (last.tick - first.tick) / 60
  if dt <= 0 then return nil end
  local produced, consumed = {}, {}
  for name, v in pairs(last.input_counts) do
    local d = v - (first.input_counts[name] or 0)
    if d > 0 then produced[name] = d / dt end
  end
  for name, v in pairs(last.output_counts) do
    local d = v - (first.output_counts[name] or 0)
    if d > 0 then consumed[name] = d / dt end
  end
  return { window = dt, produced = top(produced, 8), consumed = top(consumed, 8) }
end

-- Resumen en vivo para la GUI (solo agregados; no se guarda la lista de máquinas).
local function update_live(job)
  local live = { tick = game.tick, machines = #job.machines, cap = 0, by_status = {}, count_status = {}, recipes = {}, chests = {} }
  for _, m in pairs(job.machines) do
    local c = m.crafting_speed
    live.cap = live.cap + c
    live.by_status[m.status] = (live.by_status[m.status] or 0) + c
    live.count_status[m.status] = (live.count_status[m.status] or 0) + 1
    local r = live.recipes[m.recipe]
    if not r then
      r = { n = 0, cap = 0, working = 0, shortage = 0, blocked = 0, energy = 0 }
      live.recipes[m.recipe] = r
    end
    r.n = r.n + 1
    r.cap = r.cap + c
    if m.status == "working" then r.working = r.working + c
    elseif SHORTAGE[m.status] then r.shortage = r.shortage + c
    elseif BLOCKED[m.status] then r.blocked = r.blocked + c
    elseif ENERGY[m.status] then r.energy = r.energy + c end
  end
  live.working = live.by_status["working"] or 0
  for name, g in pairs(job.groups) do
    live.chests[name] = { count = g.count, slots = g.slots, empty = g.empty_slots }
  end
  live.rates = recent_rates()
  storage.live = live
end

--- Construye el export en memoria (mismos campos que export.json), actualiza el resumen en vivo y, solo si
--- `write` es true, escribe el JSON. Devuelve el export (lo consume engine.lua directamente: sin Python).
function M.finish(job, write)
  local force = game.forces[job.force_index]
  local surface = game.surfaces[job.surface_index]
  storage.prev_stats = storage.prev_stats or {}
  storage.prev_inventories = storage.prev_inventories or {}
  local key = job.surface_index .. ":" .. job.force_index
  local stats = take_stats(force, surface)
  local inventories = { tick = game.tick, groups = job.groups }
  local history = {}
  for i, h in ipairs(storage.history or {}) do history[i] = h end   -- copia: el muestreo sigue añadiendo mientras se analiza
  local exp = {
    schema_version = SCHEMA_VERSION,
    game_version = helpers.game_version,
    tick = game.tick,
    surface = surface.name,
    machines = job.machines,
    stats = stats,
    stats_prev = storage.prev_stats[key],   -- nil en el primer export
    inventories = inventories,
    inventories_prev = storage.prev_inventories[key],
    history = history,
    skipped = { no_recipe = job.no_recipe, recipe_from_previous = job.from_previous },
  }
  if write then write_json(exp) end
  storage.prev_stats[key] = stats
  storage.prev_inventories[key] = inventories
  update_live(job)
  return exp
end

--- Todo de una vez (comando manual): escribe el JSON y devuelve el export.
function M.run(surface, force)
  local job = M.begin(surface, force)
  M.step(job, math.huge)
  return M.finish(job, true)
end

return M
