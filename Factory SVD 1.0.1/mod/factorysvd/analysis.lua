-- FactorySVD · analysis.lua
-- Equilibrado de A, sección SVD (rango, condicionamiento, componentes, dependencias), preparación de la
-- estimación de actividad real por mínimos cuadrados acotados y ventanas de eficiencia. Puerto de
-- scaling.py / gui_payload._svd_section / observed.py. Lua puro.

local Model = require("model")
local N = require("numeric")

local An = {}
local abs, max, min = math.abs, math.max, math.min

--- A_s = D^-1 A diag(cap): columnas por capacidad (variable = utilización) y filas por flujo máximo.
function An.equilibrate(model)
  local m, n = model.m, model.n
  local cap = {}
  for j = 1, n do cap[j] = (model.capacity[j] > 0) and model.capacity[j] or 1.0 end
  local As, r = {}, {}
  for i = 1, m do
    local row, mx = {}, 0
    for j = 1, n do
      local v = model.A[i][j] * cap[j]
      row[j] = v
      if abs(v) > mx then mx = abs(v) end
    end
    if not (mx > 0) then mx = 1 end
    r[i] = mx
    for j = 1, n do row[j] = row[j] / mx end
    As[i] = row
  end
  return { As = As, row_scale = r, col_scale = cap }
end

local function argmax_abs(v)
  local best, bi = -1, 1
  for i = 1, #v do
    if abs(v[i]) > best then best, bi = abs(v[i]), i end
  end
  return bi
end

local function top_by_abs(v, k)
  local idx = {}
  for i = 1, #v do idx[i] = i end
  table.sort(idx, function(a, b)
    if abs(v[a]) ~= abs(v[b]) then return abs(v[a]) > abs(v[b]) end
    return a < b
  end)
  local out = {}
  for i = 1, min(k, #idx) do out[i] = idx[i] end
  return out
end

local function round2(x) return math.floor(x * 100 + 0.5) / 100 end

--- Sección "svd" del payload. `raw` = svd_result de A; `sc` = svd_result de A equilibrada.
function An.svd_section(model, raw, sc)
  local m, n = model.m, model.n
  local ef = N.energy_fraction(sc.S)
  local k95 = #ef
  for k = 1, #ef do
    if ef[k] >= 0.95 - 1e-12 then k95 = k; break end
  end
  local total = 0
  for _, s in ipairs(sc.S) do total = total + s * s end
  local comps = {}
  for k = 1, min(3, #sc.S) do
    local u, v = sc.U[k], sc.V[k]
    if u then
      local flip = (u[argmax_abs(u)] >= 0) and 1 or -1
      local items, procs = {}, {}
      for _, i in ipairs(top_by_abs(u, 4)) do items[#items + 1] = { model.items[i], round2(flip * u[i]) } end
      for _, j in ipairs(top_by_abs(v, 4)) do procs[#procs + 1] = { model.processes[j].label, round2(flip * v[j]) } end
      comps[#comps + 1] = { k = k, sigma = sc.S[k], energy = sc.S[k] ^ 2 / total, items = items, procs = procs }
    end
  end
  local deps = {}
  for k = raw.rank + 1, min(n, raw.rank + 5) do
    local v = raw.V[k]
    local piv = v[argmax_abs(v)]
    local nv = {}
    for j = 1, n do nv[j] = v[j] / piv end
    local order = {}
    for _, j in ipairs(top_by_abs(nv, 6)) do
      if abs(nv[j]) > 1e-9 then order[#order + 1] = string.format("%+.3g*[%s]", nv[j], model.processes[j].label) end
    end
    deps[#deps + 1] = "0 = " .. table.concat(order, " ")
  end
  local reading = {}
  if n > raw.rank then
    reading[#reading + 1] = string.format("Rango %d < %d procesos: hay %d dependencia(s) lineal(es) real(es) (rutas alternativas o ciclos).", raw.rank, n, n - raw.rank)
  else
    reading[#reading + 1] = string.format("Rango columna completo (%d): ninguna receta es combinacion lineal de otras; no hay rutas alternativas redundantes.", raw.rank)
  end
  reading[#reading + 1] = string.format("Condicionamiento: %.3g sin escalar (depende de las unidades), %.3g equilibrado (el fiable).", raw.cond_effective, sc.cond_effective)
  reading[#reading + 1] = string.format("Se necesitan %d de %d componentes para el 95 %% de la energia: %s", k95, #sc.S,
    (k95 > 0.5 * #sc.S) and "la fabrica NO es comprimible en pocas direcciones." or "hay pocas direcciones dominantes.")
  reading[#reading + 1] = "El SVD describe la estructura de la matriz; los cuellos de botella salen del diagnostico con datos reales."
  local sv = {}
  for k, s in ipairs(sc.S) do sv[k] = s end
  return { m = m, n = n, rank = raw.rank, tol = raw.tol, cond = raw.cond_effective, cond_scaled = sc.cond_effective,
           k95 = k95, null_dim = n - raw.rank, left_null_dim = m - raw.rank, sv = sv, comps = comps, deps = deps, reading = reading }
end

--- Filas del problema A+ x ~ producido, A- x ~ consumido (solo ítems con sentido en el modelo).
function An.activity_rows(model, rates)
  local pos, neg = Model.capacity_bounds(model)
  local M, y, w = {}, {}, {}
  for i, name in ipairs(model.items) do
    local r = rates[name]
    if r then
      if pos[i] > 0 then
        local row = {}
        for j = 1, model.n do local a = model.A[i][j]; row[j] = (a > 0) and a or 0 end
        M[#M + 1], y[#y + 1], w[#w + 1] = row, r[1], 1.0 / pos[i]
      end
      if neg[i] > 0 then
        local row = {}
        for j = 1, model.n do local a = model.A[i][j]; row[j] = (a < 0) and -a or 0 end
        M[#M + 1], y[#y + 1], w[#w + 1] = row, r[2], 1.0 / neg[i]
      end
    end
  end
  return M, y, w
end

--- Empaqueta el resultado de bvls en una "actividad" (x, utilización, identificabilidad, eficiencia global).
function An.activity_from(model, res)
  local x, util, sx, scap = {}, {}, 0, 0
  for j = 1, model.n do
    if res.ident[j] then
      x[j] = res.x[j]
      util[j] = (model.capacity[j] > 0) and (res.x[j] / model.capacity[j]) or 0
      sx = sx + res.x[j]
      scap = scap + model.capacity[j]
    else
      x[j], util[j] = 0, nil
    end
  end
  return { x = x, utilization = util, identified = res.ident, efficiency = (scap > 0) and (sx / scap) or nil,
           rel_residual = res.rel_residual }
end

--- Ventanas consecutivas no solapadas (>= min_window_s) del historial + snapshots; cada una con sus tasas.
function An.windows(exp, min_window_s)
  min_window_s = min_window_s or 60.0
  local by_tick, samples = {}, {}
  local function add(s)
    if s then by_tick[s.tick] = s end
  end
  for _, s in ipairs(exp.history or {}) do add(s) end
  local last_hist = nil
  for _, s in ipairs(exp.history or {}) do
    if last_hist == nil or s.tick > last_hist then last_hist = s.tick end
  end
  if exp.stats_prev and (last_hist == nil or exp.stats_prev.tick > last_hist) then add(exp.stats_prev) end
  add(exp.stats)
  for _, s in pairs(by_tick) do samples[#samples + 1] = s end
  table.sort(samples, function(a, b) return a.tick < b.tick end)
  local out, i = {}, 1
  while i < #samples do
    local j = nil
    for k = i + 1, #samples do
      if (samples[k].tick - samples[i].tick) / 60.0 >= min_window_s then j = k; break end
    end
    if not j then break end
    local rates = Model.rates_between(samples[i], samples[j])
    if rates then out[#out + 1] = { tick = math.floor((samples[i].tick + samples[j].tick) / 2), rates = rates } end
    i = j
  end
  return out
end

return An
