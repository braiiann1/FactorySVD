-- FactorySVD · engine.lua
-- Orquesta el análisis completo, 100 % dentro del mod (sin Python): modelo -> SVD de A -> SVD de A equilibrada ->
-- actividad real (mínimos cuadrados acotados) por ventanas de estadísticas -> diagnóstico -> payload.
-- Es un trabajo INCREMENTAL: E.step(job, budget) hace una cantidad acotada de operaciones por llamada, de modo que
-- el control reparte el cálculo en ticks sin bloquear el juego. El payload tiene el esquema v1 que ya lee la GUI.

local Model = require("model")
local N = require("numeric")
local An = require("analysis")
local Dg = require("diagnose")
local I = require("i18n")

local E = {}
local MAX_WINDOWS = 10      -- ventanas de eficiencia que se resuelven (las más recientes)
local MAX_FINDINGS = 40

local function trim(s, n)
  if type(s) ~= "string" then return s end
  if #s > n then return s:sub(1, n) end
  return s
end

--- exp = export en memoria (mismos campos que export.json): machines, stats, stats_prev, history, inventories, ...
function E.new(exp)
  return { exp = exp, stage = "model", done = false, ls_queue = {}, ls_results = {}, ls_i = 0 }
end

local function queue_ls(job, id, rates)
  local M, y, w = An.activity_rows(job.model, rates)
  if #M == 0 then return end
  job.ls_queue[#job.ls_queue + 1] = { id = id, M = M, y = y, w = w }
end

local function assemble(job)
  local exp, model = job.exp, job.model
  -- eficiencia por ventana (solo ventanas cuyo ajuste existe)
  local series = {}
  for _, k in ipairs(job.series_order) do
    local r = job.ls_results[k.id]
    if r and r.efficiency then series[#series + 1] = { tick = k.tick, efficiency = r.efficiency, rel_residual = r.rel_residual } end
  end
  local act = job.ls_results["obs"]
  local diag = Dg.diagnose(model, exp, job.obs, act, series)
  local sev = { alta = 0, media = 0, info = 0 }
  for _, f in ipairs(diag.findings) do sev[f.s] = sev[f.s] + 1 end
  local causes = {}
  for _, name in ipairs(diag.root_order or {}) do
    local kind = diag.root_causes[name]
    if kind ~= "consecuencia" and #causes < 8 then causes[#causes + 1] = { name, kind } end
  end
  local findings = {}
  for k = 1, math.min(MAX_FINDINGS, #diag.findings) do
    local f = diag.findings[k]
    local ev = {}
    for i = 1, math.min(4, #f.e) do ev[i] = trim(f.e[i], 170) end
    findings[k] = { c = f.c, s = f.s, t = f.t, x = f.x, e = ev }
  end
  local chains = {}
  for k = 1, math.min(6, #diag.chains) do chains[k] = diag.chains[k] end
  local win = nil
  if exp.stats and exp.stats_prev then win = (exp.stats.tick - exp.stats_prev.tick) / 60.0 end
  local eff = (#series > 0) and series[#series].efficiency or nil
  job.payload = {
    v = 1, tick = exp.tick, surface = exp.surface, source = "lua",
    summary = { machines = #exp.machines, processes = model.n, items = model.m, window_s = win, efficiency = eff,
                n_alta = sev.alta, n_media = sev.media, n_info = sev.info, causes = causes },
    svd = An.svd_section(model, job.svd_raw_res, job.svd_sc_res),
    diag = { notes = diag.notes, findings = findings, omitted = math.max(0, #diag.findings - MAX_FINDINGS), chains = chains },
    opt = {},
  }
  job.model_info = { model = model }
end

--- Avanza el trabajo. `budget` = unidades de trabajo por llamada (~ rotaciones de Jacobi). Devuelve true al terminar.
function E.step(job, budget)
  budget = budget or 150
  if job.done then return true end
  local stage = job.stage
  if stage == "model" then
    if #job.exp.machines == 0 then
      job.error = I.s("error.no_machines")
      job.done = true
      return true
    end
    job.model = Model.build(job.exp)
    job.obs = Model.observed_rates(job.exp)
    job.svd_raw = N.svd_new(job.model.A, job.model.m, job.model.n)
    job.stage = "svd_raw"
  elseif stage == "svd_raw" then
    if N.svd_step(job.svd_raw, budget) then
      job.svd_raw_res = N.svd_result(job.svd_raw)
      job.svd_raw = nil
      local sc = An.equilibrate(job.model)
      job.svd_sc = N.svd_new(sc.As, job.model.m, job.model.n)
      job.stage = "svd_scaled"
    end
  elseif stage == "svd_scaled" then
    if N.svd_step(job.svd_sc, budget) then
      job.svd_sc_res = N.svd_result(job.svd_sc)
      job.svd_sc = nil
      -- cola de mínimos cuadrados: ventana actual del export + ventanas del historial
      if job.obs then queue_ls(job, "obs", job.obs) end
      local wins = An.windows(job.exp, 60.0)
      job.series_order = {}
      local first = math.max(1, #wins - MAX_WINDOWS + 1)
      for k = first, #wins do
        local id = "win" .. k
        queue_ls(job, id, wins[k].rates)
        job.series_order[#job.series_order + 1] = { id = id, tick = wins[k].tick }
      end
      job.stage = "activity"
    end
  elseif stage == "activity" then
    local cur = job.ls_cur
    if not cur then
      job.ls_i = job.ls_i + 1
      local q = job.ls_queue[job.ls_i]
      if not q then
        job.stage = "assemble"
        return false
      end
      local ub = {}
      for j = 1, job.model.n do ub[j] = job.model.capacity[j] end
      job.ls_cur = { id = q.id, st = N.bvls_new(q.M, q.y, q.w, ub) }
      cur = job.ls_cur
    end
    if N.bvls_step(cur.st, math.max(1, math.floor(budget / 20))) then
      job.ls_results[cur.id] = An.activity_from(job.model, N.bvls_result(cur.st))
      job.ls_cur = nil
    end
  elseif stage == "assemble" then
    assemble(job)
    job.done = true
    job.stage = "done"
  end
  return job.done
end

--- Todo de una vez (tests).
function E.run(exp)
  local job = E.new(exp)
  while not E.step(job, 1000000) do end
  return job
end

function E.progress(job)
  local order = { model = 0.02, svd_raw = 0.2, svd_scaled = 0.5, activity = 0.8, assemble = 0.95, done = 1 }
  return order[job.stage] or 0
end

return E
