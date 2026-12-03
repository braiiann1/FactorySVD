-- FactorySVD · model.lua
-- Matriz de producción/consumo A (m x n) a partir de los registros de máquinas. Puerto de matrices.py.
--   filas = ítems/fluidos, columnas = procesos (receta x bonus de productividad),
--   A[i][j] = ud/s del ítem i por UNA unidad de velocidad de crafteo; producción > 0, consumo < 0.
-- Lua puro (sin API de Factorio): se prueba con texlua contra el motor Python.

local Model = {}
local max = math.max

local SHORTAGE = { item_ingredient_shortage = true, fluid_ingredient_shortage = true, no_ingredients = true }
local BLOCKED = { full_output = true }
local ENERGY = { no_power = true, low_power = true, no_fuel = true }
Model.SHORTAGE, Model.BLOCKED, Model.ENERGY = SHORTAGE, BLOCKED, ENERGY

local function stack_key(s)
  local t = s.type or "item"
  if t == "item" then return s.name end
  return t .. ":" .. s.name
end
Model.stack_key = stack_key

local function round6(x) return math.floor(x * 1e6 + 0.5) / 1e6 end

local function missing_capacity(ms)
  local shortage, any_exported = {}, false
  for _, m in ipairs(ms) do
    if SHORTAGE[m.status] then
      shortage[#shortage + 1] = m
      if m.missing ~= nil then any_exported = true end
    end
  end
  if #shortage > 0 and not any_exported then return nil end   -- export antiguo: no sabemos qué falta
  local out = {}
  for _, m in ipairs(shortage) do
    for _, k in ipairs(m.missing or {}) do out[k] = (out[k] or 0) + m.crafting_speed end
  end
  return out
end

local function group_label(g)
  if g.productivity_bonus == 0 then return g.recipe end
  return string.format("%s (prod +%g)", g.recipe, g.productivity_bonus)
end

--- Agrupa máquinas por (receta, productividad). `exp.machines` es la lista de registros del export.
function Model.build(exp)
  local buckets, keys = {}, {}
  for _, m in ipairs(exp.machines) do
    local pb = round6(m.productivity_bonus or 0)
    local key = m.recipe .. "\0" .. string.format("%.6f", pb)
    local b = buckets[key]
    if not b then
      b = { recipe = m.recipe, pb = pb, list = {} }
      buckets[key] = b
      keys[#keys + 1] = key
    end
    b.list[#b.list + 1] = m
  end
  table.sort(keys, function(a, b)
    local ba, bb = buckets[a], buckets[b]
    if ba.recipe ~= bb.recipe then return ba.recipe < bb.recipe end
    return ba.pb < bb.pb
  end)
  local processes = {}
  for _, key in ipairs(keys) do
    local b = buckets[key]
    local first = b.list[1]
    local g = { recipe = b.recipe, productivity_bonus = first.productivity_bonus or 0, energy = first.energy,
                ingredients = first.ingredients, products = first.products, n_machines = #b.list,
                capacity = 0, entities = {}, status_capacity = {}, working_capacity = 0, max_speed = 0 }
    for _, m in ipairs(b.list) do
      g.capacity = g.capacity + m.crafting_speed
      g.entities[m.entity] = (g.entities[m.entity] or 0) + 1
      g.status_capacity[m.status] = (g.status_capacity[m.status] or 0) + m.crafting_speed
      if m.status == "working" then g.working_capacity = g.working_capacity + m.crafting_speed end
      if m.crafting_speed > g.max_speed then g.max_speed = m.crafting_speed end
    end
    g.missing_capacity = missing_capacity(b.list)
    g.label = group_label(g)
    processes[#processes + 1] = g
  end
  -- ítems ordenados
  local seen, items = {}, {}
  for _, g in ipairs(processes) do
    for _, list in ipairs({ g.ingredients, g.products }) do
      for _, s in ipairs(list) do
        local k = stack_key(s)
        if not seen[k] then seen[k] = true; items[#items + 1] = k end
      end
    end
  end
  table.sort(items)
  local index = {}
  for i, k in ipairs(items) do index[k] = i end
  local A = {}
  for i = 1, #items do
    local row = {}
    for j = 1, #processes do row[j] = 0 end
    A[i] = row
  end
  local capacity = {}
  for j, g in ipairs(processes) do
    local cps = 1.0 / g.energy
    for _, s in ipairs(g.ingredients) do
      local i = index[stack_key(s)]
      A[i][j] = A[i][j] - s.amount * cps
    end
    for _, s in ipairs(g.products) do
      local i = index[stack_key(s)]
      local eff = s.amount + max(0, s.amount - (s.ignored or 0)) * g.productivity_bonus
      A[i][j] = A[i][j] + eff * cps
    end
    capacity[j] = g.capacity
  end
  return { items = items, index = index, processes = processes, A = A, capacity = capacity, m = #items, n = #processes }
end

--- Producción y consumo máximos teóricos por ítem (ud/s) con todas las máquinas al 100 %.
function Model.capacity_bounds(model)
  local pos, neg = {}, {}
  for i = 1, model.m do
    local p, q = 0, 0
    for j = 1, model.n do
      local a, c = model.A[i][j], model.capacity[j]
      if a > 0 then p = p + a * c elseif a < 0 then q = q - a * c end
    end
    pos[i], neg[i] = p, q
  end
  return pos, neg
end

--- "external" (nadie lo produce), "final" (nadie lo consume) o "intermediate". Mapa nombre -> tipo.
function Model.classify_items(model)
  local pos, neg = Model.capacity_bounds(model)
  local kinds = {}
  for i, name in ipairs(model.items) do
    if pos[i] <= 0 and neg[i] > 0 then kinds[name] = "external"
    elseif neg[i] <= 0 and pos[i] > 0 then kinds[name] = "final"
    else kinds[name] = "intermediate" end
  end
  return kinds
end

--- Tasas (producido, consumido) en ud/s entre dos snapshots acumulados; nil si no son comparables.
function Model.rates_between(a, b)
  if a == nil or b == nil or b.tick <= a.tick then return nil end
  local dt = (b.tick - a.tick) / 60.0
  local names = {}
  for _, t in ipairs({ a.input_counts, a.output_counts, b.input_counts, b.output_counts }) do
    for k in pairs(t) do names[k] = true end
  end
  local out = {}
  for name in pairs(names) do
    local dp = (b.input_counts[name] or 0) - (a.input_counts[name] or 0)
    local dc = (b.output_counts[name] or 0) - (a.output_counts[name] or 0)
    if dp < 0 or dc < 0 then return nil end
    out[name] = { dp / dt, dc / dt }
  end
  return out
end

function Model.observed_rates(exp)
  return Model.rates_between(exp.stats_prev, exp.stats)
end

return Model
