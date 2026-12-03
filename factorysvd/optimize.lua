-- FactorySVD · optimize.lua
-- Optimización de la producción (puerto de optimize.py + plan_report.py), incremental y verificada a posteriori:
--   * "max":    maximizar t con net_k >= t*d_k  (producción máxima posible)   + etapa 2: minimizar actividad total
--   * "target": ampliación mínima e_j (x_j <= cap_j + e_j) para alcanzar objetivos + etapa 2: minimizar actividad
-- Restricciones comunes: objetivo -> net_i >= objetivo; ítem externo -> net_i >= -disponibilidad (si es finita);
-- resto -> net_i >= 0; 0 <= x <= cap. `feasible` solo si la solución pasa la verificación contra TODO.
-- Lua puro; estado en tablas planas (se puede guardar en `storage`).

local Model = require("model")
local N = require("numeric")
local I = require("i18n")

local O = {}
local INF = math.huge
local abs, max, min, ceil = math.abs, math.max, math.min, math.ceil
local TOL = 1e-6

local function lower_bounds(model, targets, availability)
  local kinds = Model.classify_items(model)
  for name in pairs(targets) do
    if model.index[name] == nil then error("unknown item in targets: " .. tostring(name)) end
  end
  local lo = {}
  for i, name in ipairs(model.items) do
    if targets[name] ~= nil then
      lo[i] = targets[name]
    elseif kinds[name] == "external" then
      local avail = availability and availability[name]
      if avail == nil or avail == INF then lo[i] = -INF else lo[i] = -avail end
    else
      lo[i] = 0
    end
  end
  return lo
end

local function finite_rows(lo)
  local rows = {}
  for i = 1, #lo do
    if lo[i] > -INF then rows[#rows + 1] = i end
  end
  return rows
end

local function zeros(n)
  local r = {}
  for j = 1, n do r[j] = 0 end
  return r
end

-- ---------------------------------------------------------------- construcción de LP
-- Etapa 1 de "max": variables [x(1..n), t]
local function build_max_stage1(model, lo, d, rows)
  local n = model.n
  local A, b = {}, {}
  for _, i in ipairs(rows) do
    local row = {}
    for j = 1, n do row[j] = -model.A[i][j] end
    row[n + 1] = d[i]
    A[#A + 1], b[#b + 1] = row, -lo[i]
  end
  local ncons_items = #A
  for j = 1, n do
    local row = zeros(n + 1)
    row[j] = 1
    A[#A + 1], b[#b + 1] = row, model.capacity[j]
  end
  local c = zeros(n + 1)
  c[n + 1] = -1
  return c, A, b, ncons_items
end

-- Etapa 2 de "max": mínima actividad con t fijo; variables x(1..n)
local function build_max_stage2(model, lo, d, rows, t_fix)
  local n = model.n
  local A, b = {}, {}
  for _, i in ipairs(rows) do
    local row = {}
    for j = 1, n do row[j] = -model.A[i][j] end
    A[#A + 1], b[#b + 1] = row, -lo[i] - d[i] * t_fix
  end
  for j = 1, n do
    local row = zeros(n)
    row[j] = 1
    A[#A + 1], b[#b + 1] = row, model.capacity[j]
  end
  local c = {}
  for j = 1, n do c[j] = 1 end
  return c, A, b
end

-- Etapa 1 de "target": variables [x(1..n), e(1..n)]
local function build_exp_stage1(model, lo, rows, w)
  local n = model.n
  local A, b = {}, {}
  for _, i in ipairs(rows) do
    local row = zeros(2 * n)
    for j = 1, n do row[j] = -model.A[i][j] end
    A[#A + 1], b[#b + 1] = row, -lo[i]
  end
  local nrows = #A
  for j = 1, n do
    local row = zeros(2 * n)
    row[j], row[n + j] = 1, -1
    A[#A + 1], b[#b + 1] = row, model.capacity[j]
  end
  local c = zeros(2 * n)
  for j = 1, n do c[n + j] = w[j] end
  return c, A, b, nrows
end

local function build_exp_stage2(model, lo, rows, w, best)
  local c, A, b = build_exp_stage1(model, lo, rows, w)
  local extra = zeros(2 * model.n)
  for j = 1, model.n do extra[model.n + j] = w[j] end
  A[#A + 1], b[#b + 1] = extra, best + 1e-9 * max(1.0, best)
  local c2 = zeros(2 * model.n)
  for j = 1, model.n do c2[j] = 1 end
  return c2, A, b
end

local function verify(model, x, lo, upper, d_t)
  local net, worst = {}, 0
  for i = 1, model.m do
    local s = 0
    local row = model.A[i]
    for j = 1, model.n do s = s + row[j] * x[j] end
    net[i] = s
    local need = lo[i] + (d_t and d_t[i] or 0)
    if lo[i] > -INF and need - s > worst then worst = need - s end
  end
  for j = 1, model.n do
    if -x[j] > worst then worst = -x[j] end
    if upper and upper[j] < INF and x[j] - upper[j] > worst then worst = x[j] - upper[j] end
  end
  return worst, net
end

-- ---------------------------------------------------------------- trabajos
--- spec = { mode = "max"|"target", items = { {nombre, valor}, ... }, availability = { nombre = ud/s } }
--- "max": valor = peso (>0); "target": valor = objetivo ud/s (>=0).
function O.new_job(model, obs, spec)
  if not spec.items or #spec.items == 0 then error("at least one item is required") end
  local job = { kind = spec.mode, model = model, obs = obs, spec = spec, status = "running", done = false,
                phase = "s1", levels = {}, level_queue = {} }
  local targets, d = {}, zeros(model.m)
  if spec.mode == "max" then
    for _, p in ipairs(spec.items) do
      if p[2] <= 0 then error("weights must be positive") end
      targets[p[1]] = 0
    end
    job.lo = lower_bounds(model, targets, spec.availability)
    for _, p in ipairs(spec.items) do d[model.index[p[1]]] = p[2] end
    job.d, job.rows = d, finite_rows(job.lo)
    local c, A, b, nitems = build_max_stage1(model, job.lo, d, job.rows)
    job.lp, job.nitems = N.lp_new(c, A, b), nitems
  else
    for _, p in ipairs(spec.items) do targets[p[1]] = p[2] end
    job.lo = lower_bounds(model, targets, spec.availability)
    job.rows = finite_rows(job.lo)
    job.w = {}
    for j = 1, model.n do job.w[j] = 1 end
    local c, A, b, nitems = build_exp_stage1(model, job.lo, job.rows, job.w)
    job.lp, job.nitems = N.lp_new(c, A, b), nitems
  end
  return job
end

local function level_lp(model, item, availability)
  local targets = { [item] = 0 }
  local lo = lower_bounds(model, targets, availability)
  local d = zeros(model.m)
  d[model.index[item]] = 1
  local rows = finite_rows(lo)
  local c, A, b = build_max_stage1(model, lo, d, rows)
  return N.lp_new(c, A, b)
end

local function fail(job, st)
  job.status = st
  job.done = true
  job.failed = true
end

local function start_levels(job)
  job.phase = "levels"
  for _, p in ipairs(job.spec.items) do job.level_queue[#job.level_queue + 1] = p[1] end
  job.level_i = 0
end

local function next_level(job)
  job.level_i = job.level_i + 1
  local item = job.level_queue[job.level_i]
  if not item then
    job.done = true
    return
  end
  job.lp = level_lp(job.model, item, job.spec.availability)
end

local function advance(job, st)
  local model = job.model
  local n = model.n
  if job.phase == "s1" then
    if st ~= "optimal" then return fail(job, st) end
    local r = N.lp_result(job.lp)
    job.stage1 = r
    if job.kind == "max" then
      job.t = r.z[n + 1]
      local t_fix = job.t * (1 - 1e-9)
      job.t_fix = t_fix
      local c, A, b = build_max_stage2(model, job.lo, job.d, job.rows, t_fix)
      job.lp = N.lp_new(c, A, b)
    else
      local best = r.objective
      job.best = best
      local c, A, b = build_exp_stage2(model, job.lo, job.rows, job.w, best)
      job.lp = N.lp_new(c, A, b)
    end
    job.phase = "s2"
  elseif job.phase == "s2" then
    local r1 = job.stage1
    local x = {}
    if st == "optimal" then
      local r2 = N.lp_result(job.lp)
      for j = 1, n do x[j] = r2.z[j] end
    else
      for j = 1, n do x[j] = r1.z[j] end
    end
    job.x = x
    start_levels(job)
    next_level(job)
  elseif job.phase == "levels" then
    local item = job.level_queue[job.level_i]
    if st == "optimal" then
      local r = N.lp_result(job.lp)
      job.levels[item] = r.z[n + 1]
    else
      job.levels[item] = false
    end
    next_level(job)
  end
end

--- Hasta `units` pivotes en total. Devuelve true cuando el trabajo ha terminado.
function O.step(job, units)
  if job.done then return true end
  local st = N.lp_step(job.lp, units)
  if st ~= "running" then advance(job, st) end
  return job.done
end

-- ---------------------------------------------------------------- resultado -> bloque del payload
local function working_cap(model, j) return model.processes[j].working_capacity end

local function process_rows(model, x, extra, relevant)
  local rows = {}
  for j, g in ipairs(model.processes) do
    local cur = working_cap(model, j)
    if not (x[j] < 1e-9 and cur < 1e-9) then
      local d = x[j] - cur
      if not (abs(d) < 0.05 * max(cur, x[j], 1e-9) and extra[j] < 1e-9) then
        local outs = {}
        for _, s in ipairs(g.products) do
          local key = Model.stack_key(s)
          if relevant[key] then outs[#outs + 1] = key end
        end
        local why
        if extra[j] > 1e-9 then
          why = (#outs > 0) and I.s("opt.why_bottleneck", table.concat(outs, ", ")) or I.s("opt.why_bottleneck_generic")
        elseif d > 0 then
          why = (#outs > 0) and I.s("opt.why_up", table.concat(outs, ", ")) or I.s("opt.why_up_generic")
        elseif x[j] < 1e-9 then
          why = I.s("opt.why_not_needed")
        else
          why = I.s("opt.why_can_lower")
        end
        rows[#rows + 1] = { process = g.label, cap = g.capacity, now = cur, rec = x[j], delta = d,
                            add = (extra[j] > 1e-9) and extra[j] or 0, why = why }
      end
    end
  end
  table.sort(rows, function(a, b)
    local aa, bb = (a.add > 0) and 0 or 1, (b.add > 0) and 0 or 1
    if aa ~= bb then return aa < bb end
    if abs(a.delta) ~= abs(b.delta) then return abs(a.delta) > abs(b.delta) end
    return a.process < b.process
  end)
  while #rows > 14 do rows[#rows] = nil end
  return rows
end

local function binding_list(model, duals, rows, with_caps)
  local out = {}
  for k, i in ipairs(rows) do
    local y = duals[k]
    if abs(y) > 1e-9 then out[#out + 1] = { type = "item", name = model.items[i], v = -y } end
  end
  if with_caps then
    for j = 1, model.n do
      local y = duals[#rows + j]
      if abs(y) > 1e-9 then out[#out + 1] = { type = "capacidad", name = model.processes[j].label, v = -y } end
    end
  end
  table.sort(out, function(a, b)
    if abs(a.v) ~= abs(b.v) then return abs(a.v) > abs(b.v) end
    return a.name < b.name
  end)
  while #out > 6 do out[#out] = nil end
  return out
end

--- Bloque "opt" del payload (misma estructura que gui_payload._opt_block).
function O.block(job)
  local model, spec = job.model, job.spec
  local names, parts = {}, {}
  for _, p in ipairs(spec.items) do
    names[#names + 1] = p[1]
    parts[#parts + 1] = I.s("opt.target_part", p[1], string.format("%g", p[2]))
  end
  local title
  if spec.mode == "max" then
    title = I.s("opt.title_max", table.concat(names, ", "))
  elseif #spec.items == 1 then
    title = I.s("opt.title_target", spec.items[1][1], string.format("%g", spec.items[1][2]))
  else
    title = I.s("opt.title_target_multi", I.join(", ", parts))
  end
  local block = { kind = spec.mode, title = title }
  if job.failed then
    block.ok, block.status = false, job.status
    if job.status == "infeasible" and spec.mode == "target" then
      block.msg = I.s("opt.msg_target_infeasible")
    elseif job.status == "infeasible" and spec.mode == "max" then
      block.msg = I.s("opt.msg_max_infeasible")
    else
      block.msg = I.s("opt.msg_solver_status", tostring(job.status))
    end
    return block
  end
  local x = job.x
  local extra, objective, viol, net
  local upper = {}
  if spec.mode == "max" then
    objective = job.t
    local dt = {}
    for i = 1, model.m do dt[i] = job.t_fix * job.d[i] end
    viol, net = verify(model, x, job.lo, model.capacity, dt)
    extra = nil
  else
    extra = {}
    for j = 1, model.n do
      local e = max(x[j] - model.capacity[j], 0)
      extra[j] = (e < 1e-9) and 0 or e
    end
    for j = 1, model.n do upper[j] = INF end
    viol, net = verify(model, x, job.lo, upper)
    objective = 0
    for j = 1, model.n do objective = objective + job.w[j] * extra[j] end
    local v2 = 0
    for j = 1, model.n do v2 = max(v2, x[j] - model.capacity[j] - extra[j]) end
    viol = max(viol, v2)
  end
  block.ok = viol <= TOL
  block.status = block.ok and "optimal" or "invalid"
  block.msg = block.ok and "" or I.s("opt.msg_invalid")
  if not block.ok then return block end
  block.objective, block.violation = objective, viol
  -- niveles de producción (las cuatro cantidades) por ítem
  local pos = Model.capacity_bounds(model)
  block.levels = {}
  for _, p in ipairs(spec.items) do
    local i = model.index[p[1]]
    local snap = 0
    for j = 1, model.n do
      local a = model.A[i][j]
      if a > 0 then snap = snap + a * working_cap(model, j) end
    end
    local mp = job.levels[p[1]]
    block.levels[#block.levels + 1] = {
      item = p[1], theoretical = pos[i], max_possible = (mp ~= false) and mp or nil,
      observed = (job.obs and job.obs[p[1]]) and job.obs[p[1]][1] or nil, snapshot = snap,
      recommended = (spec.mode == "max") and (objective * p[2]) or p[2] }
  end
  local relevant = {}
  for _, nme in ipairs(names) do relevant[nme] = true end
  local duals1 = job.stage1.duals
  local bind
  if spec.mode == "max" then
    bind = binding_list(model, duals1, job.rows, true)
  else
    bind = binding_list(model, duals1, job.rows, false)
  end
  for _, bd in ipairs(bind) do
    if bd.type == "item" then relevant[bd.name] = true end
  end
  block.rows = process_rows(model, x, extra or zeros(model.n), relevant)
  if extra then
    block.machines = {}
    for j, g in ipairs(model.processes) do
      if extra[j] > 1e-9 then
        local kinds = {}
        for k in pairs(g.entities) do kinds[#kinds + 1] = k end
        table.sort(kinds)
        block.machines[#block.machines + 1] = { p = g.label, n = ceil(extra[j] / g.max_speed - 1e-9), uv = extra[j], kinds = table.concat(kinds, ", ") }
      end
    end
  end
  block.binding = bind
  return block
end

--- Conveniencia (tests): resuelve todo de una vez y devuelve el bloque.
function O.solve(model, obs, spec)
  local job = O.new_job(model, obs, spec)
  while not O.step(job, 1000000) do end
  return O.block(job), job
end

return O
