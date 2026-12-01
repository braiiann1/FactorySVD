-- FactorySVD · control.lua (Factorio 2.1)
-- Todo corre DENTRO del mod, sin Python: recolección de la fábrica -> análisis (SVD, actividad, diagnóstico) ->
-- optimización bajo petición. Cada fase es un trabajo incremental repartido en ticks (no bloquea el juego) y
-- se guarda en `storage`. Trabajo continuo: solo el muestreo de estadísticas cada 30 s y, si está activado, el
-- análisis automático cada N minutos (ajuste del mod).
local export = require("export")
local testfactory = require("testfactory")
local gui = require("gui")
local engine = require("engine")
local optimize = require("optimize")
local Model = require("model")

local SCAN_BUDGET = 150            -- entidades por tick durante la recolección
local ENGINE_BUDGET = 150          -- unidades de trabajo por tick durante el análisis
local OPT_PIVOTS = 4               -- pivotes del símplex por tick
local HISTORY_PERIOD = 60 * 30     -- 30 s

local on_tick_work                 -- declarada abajo; se registra mientras haya trabajo

local function busy()
  return storage.scan or storage.engine or storage.optjob
end

local function ensure_tick()
  script.on_event(defines.events.on_tick, on_tick_work)
end

local function notify(player, msg)
  if player then player.print(msg) end
end

-- ---------------------------------------------------------------- fases
local function start_engine(exp)
  storage.engine = engine.new(exp)
  ensure_tick()
end

local function step_scan()
  local job = storage.scan
  local ok, done = pcall(export.step, job, SCAN_BUDGET)
  if not ok then
    storage.scan = nil
    gui.set_progress(0, "Error al recolectar: " .. tostring(done))
    return
  end
  if done then
    local ok2, exp = pcall(export.finish, job, job.write or settings.global["factorysvd-write-export"].value)
    storage.scan = nil
    storage.last_scan_tick = game.tick
    if ok2 then start_engine(exp) else gui.set_progress(0, "Error al recolectar: " .. tostring(exp)) end
  else
    gui.set_progress(0.4 * export.progress(job), "Recolectando la fábrica...")
  end
end

local function step_engine()
  local job = storage.engine
  local ok, done = pcall(engine.step, job, ENGINE_BUDGET)
  if not ok then
    storage.engine = nil
    gui.set_progress(0, "Error en el análisis: " .. tostring(done))
    return
  end
  if done then
    storage.engine = nil
    if job.error then
      gui.set_progress(0, job.error)
    else
      storage.payload = job.payload
      storage.model = job.model
      storage.obs = job.obs
      storage.analysis_tick = game.tick
      gui.set_progress(1, string.format("Análisis listo (%d máquinas, %d procesos).", job.payload.summary.machines, job.payload.summary.processes))
      gui.on_analysis_finished()
    end
  else
    gui.set_progress(0.4 + 0.6 * engine.progress(job), "Analizando (SVD, actividad, diagnóstico)...")
  end
end

local function step_opt()
  local job = storage.optjob
  local ok, done = pcall(optimize.step, job, OPT_PIVOTS)
  if not ok then
    storage.optjob = nil
    gui.set_progress(0, "Error al optimizar: " .. tostring(done))
    return
  end
  if done then
    storage.optjob = nil
    local okb, block = pcall(optimize.block, job)
    if okb and storage.payload then
      storage.payload.opt = { block }
      gui.set_progress(1, "Optimización lista.")
      gui.on_analysis_finished()
    else
      gui.set_progress(0, "Error al optimizar: " .. tostring(block))
    end
  else
    gui.set_progress(0.5, "Optimizando...")
  end
end

on_tick_work = function()
  if storage.scan then step_scan()
  elseif storage.engine then step_engine()
  elseif storage.optjob then step_opt()
  else script.on_event(defines.events.on_tick, nil) end
end

local function start_scan(surface, force, write)
  if busy() then return false end
  local job = export.begin(surface, force)
  job.write = write
  storage.scan = job
  ensure_tick()
  gui.set_progress(0, "Recolectando la fábrica...")
  return true
end

local function request_opt(player, mode)
  local form = storage.opt_form or {}
  if busy() then gui.set_status(player, "Espera: hay un cálculo en curso."); return end
  if not storage.model then gui.set_status(player, "Primero actualiza los datos (el análisis aún no existe)."); return end
  local item = form.item
  if not item then gui.set_status(player, "Elige un producto."); return end
  if storage.model.index[item] == nil then gui.set_status(player, "Ese ítem no interviene en ninguna receta de tus máquinas."); return end
  local rate = tonumber(form.rate or "")
  if mode == "target" and (not rate or rate < 0) then gui.set_status(player, "Escribe un objetivo numérico en ud/s."); return end
  local avail = nil
  if form.limit ~= false and storage.obs then          -- materias primas limitadas a su suministro observado
    avail = {}
    for name, kind in pairs(Model.classify_items(storage.model)) do
      if kind == "external" and storage.obs[name] then avail[name] = storage.obs[name][1] end
    end
  end
  local ok, job = pcall(optimize.new_job, storage.model, storage.obs,
    { mode = mode, items = { { item, (mode == "max") and 1 or rate } }, availability = avail })
  if not ok then gui.set_status(player, "No se pudo plantear el problema: " .. tostring(job)); return end
  storage.optjob = job
  ensure_tick()
  gui.set_progress(0.5, "Optimizando...")
end

script.on_load(function()
  if busy() then script.on_event(defines.events.on_tick, on_tick_work) end
end)

-- ---------------------------------------------------------------- muestreo y análisis automático
local function auto_scan()
  local player = game.connected_players[1]
  local surface = player and player.surface or game.surfaces["nauvis"]
  local force = game.forces["player"]
  if surface and force then start_scan(surface, force, false) end
end

script.on_nth_tick(HISTORY_PERIOD, function()
  local force = game.forces["player"]
  local player = game.connected_players[1]
  local surface = player and player.surface or game.surfaces["nauvis"]
  if force and surface then export.sample_history(force, surface) end
  local mins = settings.global["factorysvd-auto-minutes"].value
  if mins > 0 and not busy() then
    local last = storage.last_scan_tick
    if (last == nil and game.tick >= 3600) or (last ~= nil and game.tick - last >= mins * 3600) then auto_scan() end
  end
end)

-- ---------------------------------------------------------------- jugadores y eventos de GUI
script.on_init(function()
  for _, player in pairs(game.players) do gui.ensure_button(player) end
end)

script.on_configuration_changed(function()
  storage.scan, storage.engine, storage.optjob = nil, nil, nil
  storage.payload, storage.model, storage.obs = nil, nil, nil
  for _, player in pairs(game.players) do
    gui.close(player)
    gui.ensure_button(player)
  end
end)

script.on_event(defines.events.on_player_created, function(event)
  gui.ensure_button(game.get_player(event.player_index))
end)

script.on_event(defines.events.on_gui_click, function(event)
  local el = event.element
  if not (el and el.valid) then return end
  local player = game.get_player(event.player_index)
  local name = el.name
  if name == "factorysvd_toggle" then gui.toggle(player)
  elseif name == "factorysvd_close" then gui.close(player)
  elseif name == "factorysvd_refresh" then
    if not start_scan(player.surface, player.force, false) then gui.set_status(player, "Ya hay un cálculo en curso.") end
  elseif name == "factorysvd_apply" then gui.apply_payload(player)
  elseif name == "factorysvd_clear" then gui.clear_payload(player)
  elseif name == "factorysvd_opt_max" then request_opt(player, "max")
  elseif name == "factorysvd_opt_target" then request_opt(player, "target")
  end
end)

script.on_event(defines.events.on_gui_elem_changed, function(event)
  local el = event.element
  if el and el.valid and el.name == "factorysvd_opt_item" then
    storage.opt_form = storage.opt_form or {}
    storage.opt_form.item = el.elem_value
  end
end)

script.on_event(defines.events.on_gui_text_changed, function(event)
  local el = event.element
  if el and el.valid and el.name == "factorysvd_opt_rate" then
    storage.opt_form = storage.opt_form or {}
    storage.opt_form.rate = el.text
  end
end)

script.on_event(defines.events.on_gui_checked_state_changed, function(event)
  local el = event.element
  if el and el.valid and el.name == "factorysvd_opt_limit" then
    storage.opt_form = storage.opt_form or {}
    storage.opt_form.limit = el.state
  end
end)

script.on_event(defines.events.on_gui_closed, function(event)
  local el = event.element
  if el and el.valid and el.name == "factorysvd_frame" then el.destroy() end
end)

script.on_event("factorysvd-toggle", function(event)
  gui.toggle(game.get_player(event.player_index))
end)

-- ---------------------------------------------------------------- comandos
local function reply(cmd, msg)
  local player = cmd.player_index and game.get_player(cmd.player_index) or nil
  if player then player.print(msg) else game.print(msg) end
end

commands.add_command("factorysvd", "Abre o cierra el panel de FactorySVD", function(cmd)
  local player = cmd.player_index and game.get_player(cmd.player_index) or nil
  if player then gui.toggle(player) end
end)

commands.add_command("factorysvd-export",
  "Exporta máquinas, cofres y estadísticas a script-output/factorysvd/export.json (de una vez; para el motor Python externo)",
  function(cmd)
    local player = cmd.player_index and game.get_player(cmd.player_index) or nil
    local surface = player and player.surface or game.surfaces["nauvis"]
    local force = player and player.force or game.forces["player"]
    local ok, exp = pcall(export.run, surface, force)
    if ok then
      reply(cmd, ("[FactorySVD] %d máquinas exportadas (%d sin receta omitidas)."):format(#exp.machines, exp.skipped.no_recipe))
    else
      reply(cmd, "[FactorySVD] Error al exportar: " .. tostring(exp))
    end
  end)

commands.add_command("factorysvd-testfactory",
  "Crea ensambladores de prueba (cable, engranajes, circuitos) junto al jugador",
  function(cmd)
    local player = cmd.player_index and game.get_player(cmd.player_index) or nil
    if not player then reply(cmd, "[FactorySVD] Este comando requiere un jugador."); return end
    local ok, created, failed = pcall(testfactory.build, player.surface, player.force, player.position)
    if ok then
      reply(cmd, ("[FactorySVD] Fábrica de prueba: %d creadas, %d fallidas."):format(created, failed))
    else
      reply(cmd, "[FactorySVD] Error: " .. tostring(created))
    end
  end)
