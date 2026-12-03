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
local I = require("i18n")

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
    gui.set_progress(0, I.s("status.scan_error", tostring(done)))
    return
  end
  if done then
    local ok2, exp = pcall(export.finish, job, job.write or settings.global["factorysvd-write-export"].value)
    storage.scan = nil
    storage.last_scan_tick = game.tick
    if ok2 then start_engine(exp) else gui.set_progress(0, I.s("status.scan_error", tostring(exp))) end
  else
    gui.set_progress(0.4 * export.progress(job), I.s("status.scanning"))
  end
end

local function step_engine()
  local job = storage.engine
  local ok, done = pcall(engine.step, job, ENGINE_BUDGET)
  if not ok then
    storage.engine = nil
    gui.set_progress(0, I.s("status.analysis_error", tostring(done)))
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
      gui.set_progress(1, I.s("status.analysis_done", tostring(job.payload.summary.machines), tostring(job.payload.summary.processes)))
      gui.on_analysis_finished()
    end
  else
    gui.set_progress(0.4 + 0.6 * engine.progress(job), I.s("status.analyzing"))
  end
end

local function step_opt()
  local job = storage.optjob
  local ok, done = pcall(optimize.step, job, OPT_PIVOTS)
  if not ok then
    storage.optjob = nil
    gui.set_progress(0, I.s("status.opt_error", tostring(done)))
    return
  end
  if done then
    storage.optjob = nil
    local okb, block = pcall(optimize.block, job)
    if okb and storage.payload then
      storage.payload.opt = { block }
      gui.set_progress(1, I.s("status.opt_done"))
      gui.on_analysis_finished()
    else
      gui.set_progress(0, I.s("status.opt_error", tostring(block)))
    end
  else
    gui.set_progress(0.5, I.s("status.optimizing"))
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
  gui.set_progress(0, I.s("status.scanning"))
  return true
end

local function request_opt(player, mode)
  local form = storage.opt_form or {}
  if busy() then gui.set_status(player, I.s("status.busy")); return end
  if not storage.model then gui.set_status(player, I.s("status.need_data")); return end
  local item = form.item
  if not item then gui.set_status(player, I.s("status.pick_product")); return end
  if storage.model.index[item] == nil then gui.set_status(player, I.s("status.unknown_item")); return end
  local rate = tonumber(form.rate or "")
  if mode == "target" and (not rate or rate < 0) then gui.set_status(player, I.s("status.need_rate")); return end
  local avail = nil
  if form.limit ~= false and storage.obs then          -- materias primas limitadas a su suministro observado
    avail = {}
    for name, kind in pairs(Model.classify_items(storage.model)) do
      if kind == "external" and storage.obs[name] then avail[name] = storage.obs[name][1] end
    end
  end
  local ok, job = pcall(optimize.new_job, storage.model, storage.obs,
    { mode = mode, items = { { item, (mode == "max") and 1 or rate } }, availability = avail })
  if not ok then gui.set_status(player, I.s("status.opt_plan_error", tostring(job))); return end
  storage.optjob = job
  ensure_tick()
  gui.set_progress(0.5, I.s("status.optimizing"))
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
    if not start_scan(player.surface, player.force, false) then gui.set_status(player, I.s("status.exists_running")) end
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

commands.add_command("factorysvd", I.s("command.factorysvd_help"), function(cmd)
  local player = cmd.player_index and game.get_player(cmd.player_index) or nil
  if player then gui.toggle(player) end
end)

commands.add_command("factorysvd-export", I.s("command.export_help"), function(cmd)
  local player = cmd.player_index and game.get_player(cmd.player_index) or nil
  local surface = player and player.surface or game.surfaces["nauvis"]
  local force = player and player.force or game.forces["player"]
  local ok, exp = pcall(export.run, surface, force)
  if ok then
    reply(cmd, I.s("command.exported", tostring(#exp.machines), tostring(exp.skipped.no_recipe)))
  else
    reply(cmd, I.s("command.export_error", tostring(exp)))
  end
end)

commands.add_command("factorysvd-testfactory", I.s("command.testfactory_help"), function(cmd)
  local player = cmd.player_index and game.get_player(cmd.player_index) or nil
  if not player then reply(cmd, I.s("command.need_player")); return end
  local ok, created, failed = pcall(testfactory.build, player.surface, player.force, player.position)
  if ok then
    reply(cmd, I.s("command.testfactory_done", tostring(created), tostring(failed)))
  else
    reply(cmd, I.s("command.testfactory_error", tostring(created)))
  end
end)
