-- FactorySVD · gui.lua  (Factorio 2.1)
-- Panel con pestañas: RESUMEN, DIAGNÓSTICO, ESTRUCTURA (SVD), OPTIMIZACIÓN y AVANZADO.
-- Todo se calcula DENTRO del mod (engine.lua / optimize.lua), sin Python: la recolección lanza el análisis
-- (SVD, actividad real, diagnóstico) y la optimización se pide desde el formulario de la pestaña correspondiente.
-- storage.payload (esquema v1) es lo que se dibuja; opcionalmente se puede sustituir pegando un análisis
-- generado con el motor Python externo (pestaña AVANZADO).
--
-- La GUI está pensada para leerse sin saber matemáticas: primero el estado general y qué mirar, después los
-- detalles. Los términos técnicos (rango, condicionamiento, núcleo, precio sombra) llevan una explicación corta
-- al lado para que el panel siga siendo útil aunque no se conozca la SVD.

local mod_gui = require("mod-gui")

local M = {}

local FRAME = "factorysvd_frame"
local COLOR = {
  alta = { r = 1.0, g = 0.4, b = 0.4 }, media = { r = 1.0, g = 0.8, b = 0.3 }, info = { r = 0.7, g = 0.85, b = 1.0 },
  dim = { r = 0.7, g = 0.7, b = 0.7 }, ok = { r = 0.5, g = 0.9, b = 0.5 }, head = { r = 1.0, g = 0.9, b = 0.6 },
}
local SEV_RANK = { alta = 1, media = 2, info = 3 }
local SEV_ES = { alta = "ALTA", media = "MEDIA", info = "INFO" }
local STATE_ES = {
  working = "trabajando", item_ingredient_shortage = "faltan ingredientes", fluid_ingredient_shortage = "falta fluido",
  no_ingredients = "sin ingredientes", full_output = "salida llena", no_power = "sin energía", low_power = "poca energía",
  no_fuel = "sin combustible", disabled_by_control_behavior = "desactivada", marked_for_deconstruction = "marcada para desmontar",
}
local CAUSE_ES = {
  externo = "no llega materia prima suficiente", energia = "falta energía o combustible",
  capacidad = "capacidad insuficiente", transporte = "problema de transporte",
  logistica = "problema de distribución", consecuencia = "consecuencia de otra escasez",
  parcial = "producción intermitente",
}
local CAT_ORDER = { "cuello_de_botella", "recurso_insuficiente", "logistica", "infrautilizada", "desequilibrio", "capacidad", "eficiencia" }
local CAT_TITLE = {
  cuello_de_botella = "Cuellos de botella", recurso_insuficiente = "Recursos insuficientes", logistica = "Logística / distribución",
  infrautilizada = "Máquinas infrautilizadas", desequilibrio = "Desequilibrios producción/consumo", capacidad = "Capacidad", eficiencia = "Eficiencia",
}
local NO_ANALYSIS = "Aún no hay análisis. Pulsa «Actualizar datos» (abajo): se calcula solo, dentro del juego, repartido en ticks."
local PY_HINT = "python -m factorysvd gui-payload export.json --prev export_anterior.json --maximize ITEM --target ITEM=RATE"

-- ---------------------------------------------------------------- utilidades de dibujo
local function fmt(x, d)
  if type(x) ~= "number" then return "-" end
  return string.format("%." .. (d or 2) .. "f", x)
end

local function int(x)
  if type(x) ~= "number" then return 0 end
  return math.floor(x + 0.5)
end

local function add_text(parent, caption, opts)
  opts = opts or {}
  local l = parent.add{ type = "label", caption = caption }
  l.style.single_line = false
  l.style.maximal_width = opts.width or 720
  if opts.color then l.style.font_color = opts.color end
  if opts.bold then l.style.font = "default-bold" end
  if opts.large then l.style.font = "default-large-bold" end
  if opts.indent then l.style.left_margin = opts.indent end
  return l
end

local function add_grid(parent, headers, rows, opts)
  opts = opts or {}
  local t = parent.add{ type = "table", column_count = #headers }
  t.style.horizontal_spacing = opts.hspace or 14
  t.style.vertical_spacing = 3
  for _, h in ipairs(headers) do
    local l = t.add{ type = "label", caption = h }
    l.style.font = "default-bold"
    l.style.font_color = COLOR.head
  end
  for _, row in ipairs(rows) do
    for i = 1, #headers do
      local l = t.add{ type = "label", caption = tostring(row[i] == nil and "" or row[i]) }
      l.style.single_line = false
      l.style.maximal_width = (i == #headers) and (opts.last_width or 360) or (opts.width or 220)
    end
  end
  return t
end

local function add_progress(parent, value)
  local bar = parent.add{ type = "progressbar", value = math.max(0, math.min(1, value)) }
  bar.style.horizontally_stretchable = true
  return bar
end

local function add_kpi(parent, value, caption, color)
  local col = parent.add{ type = "flow", direction = "vertical" }
  col.style.vertical_spacing = 0
  local v = col.add{ type = "label", caption = value }
  v.style.font = "default-large-bold"
  v.style.font_color = color or COLOR.head
  local c = col.add{ type = "label", caption = caption }
  c.style.font_color = COLOR.dim
  c.style.single_line = false
  c.style.maximal_width = 150
  return col
end

local function add_kpi_row(parent, entries)
  local row = parent.add{ type = "flow", direction = "horizontal" }
  row.style.horizontal_spacing = 24
  row.style.vertical_align = "top"
  for _, e in ipairs(entries) do add_kpi(row, e[1], e[2], e[3]) end
end

local function add_section(parent, title, hint)
  parent.add{ type = "line" }
  add_text(parent, title, { large = true, color = COLOR.head })
  if hint then add_text(parent, hint, { color = COLOR.dim }) end
end

local function age_text(tick)
  if type(tick) ~= "number" then return "hace ?" end
  return string.format("hace %.1f min", (game.tick - tick) / 3600)
end

local function freshness()
  local p = storage.payload
  if not p then return "Sin análisis todavía", COLOR.dim end
  local tick = tonumber(p.tick) or game.tick
  local mins = (game.tick - tick) / 3600
  if mins < 1 then return "Datos recién actualizados", COLOR.ok end
  if mins >= 10 then return string.format("Datos de hace %.0f min - conviene actualizar", mins), COLOR.media end
  return string.format("Datos de hace %.0f min", mins), COLOR.ok
end

local function source_text(p)
  return (p and p.source == "lua") and "calculado en el juego" or "importado del motor Python"
end

local function cause_text(kind)
  return CAUSE_ES[kind] or tostring(kind)
end

-- ---------------------------------------------------------------- RESUMEN
local function main_cause(r)
  local other = r.cap - r.working - r.shortage - r.blocked - r.energy
  local best, name = r.shortage, "faltan ingredientes"
  if r.blocked > best then best, name = r.blocked, "salida llena" end
  if r.energy > best then best, name = r.energy, "sin energía/combustible" end
  if other > best then name = "otros estados" end
  return name
end

local function render_summary(c)
  c.clear()
  local live = storage.live
  local p = storage.payload

  add_text(c, "Resumen de la fábrica", { large = true, color = COLOR.head })
  add_text(c, "Una foto rápida de cómo está trabajando la fábrica y qué conviene mirar primero.", { color = COLOR.dim })

  if live then
    local share = live.cap > 0 and live.working / live.cap or 0
    local eff = p and p.summary and p.summary.efficiency
    local n_alta = p and p.summary and int(p.summary.n_alta) or 0
    local share_color = share >= 0.85 and COLOR.ok or (share >= 0.5 and COLOR.media or COLOR.alta)
    local eff_color = COLOR.dim
    if eff then eff_color = eff >= 0.85 and COLOR.ok or (eff >= 0.5 and COLOR.media or COLOR.alta) end
    add_kpi_row(c, {
      { tostring(int(live.machines)), "máquinas con receta", COLOR.head },
      { string.format("%.0f %%", share * 100), "capacidad trabajando ahora", share_color },
      { eff and string.format("%.0f %%", eff * 100) or "-", "eficiencia estimada", eff_color },
      { tostring(n_alta), "hallazgos de prioridad alta", n_alta > 0 and COLOR.alta or COLOR.ok },
    })
    add_text(c, string.format("Instantánea %s - %d máquinas - capacidad instalada %.1f unidades de velocidad.",
      age_text(live.tick), live.machines, live.cap), { color = COLOR.dim })
    add_progress(c, share)
    add_text(c, string.format("Capacidad trabajando ahora: %.0f %% (foto del instante, no un promedio).", share * 100),
      { color = COLOR.dim })
  else
    add_text(c, "Todavía no hay datos de la fábrica. Pulsa «Actualizar datos» (abajo): el análisis se reparte en varios ticks y no bloquea el juego.", { color = COLOR.dim })
  end

  add_section(c, "Qué mirar primero", "Un resumen en lenguaje llano de lo más importante.")
  if p then
    local s = p.summary or {}
    if (s.n_alta or 0) > 0 then
      add_text(c, string.format("Hay %d hallazgo(s) de prioridad alta. En «Diagnóstico» tienes la causa y la evidencia.", int(s.n_alta)), { color = COLOR.alta })
    else
      add_text(c, "No hay hallazgos de prioridad alta con los datos actuales.", { color = COLOR.ok })
    end
    if s.causes and #s.causes > 0 then
      add_text(c, "Recursos que limitan la producción:", { bold = true })
      for _, cause in ipairs(s.causes) do
        add_text(c, "  - " .. tostring(cause[1]) .. ": " .. cause_text(cause[2]), { color = COLOR.media })
      end
    else
      add_text(c, "No se ha identificado un recurso limitante claro.", { color = COLOR.dim })
    end
    if s.efficiency then
      add_text(c, string.format("Eficiencia estimada: %.1f %% de la capacidad instalada se usa de verdad (promedio por ventanas de estadísticas).", s.efficiency * 100))
    else
      add_text(c, "Eficiencia estimada: aún no hay ventanas de estadísticas suficientes (espera unos minutos).", { color = COLOR.dim })
    end
    add_text(c, string.format("%d procesos (recetas) y %d ítems/fluidos en el modelo. Hallazgos: %d altos, %d medios, %d informativos.",
      int(s.processes), int(s.items), int(s.n_alta), int(s.n_media), int(s.n_info)), { color = COLOR.dim })
    add_text(c, string.format("Análisis del tick %d (%s), %s.", int(p.tick), age_text(p.tick), source_text(p)), { color = COLOR.dim })
  else
    add_text(c, NO_ANALYSIS, { color = COLOR.dim })
  end

  if live then
    add_section(c, "Detalle del instante", "La foto de las máquinas en el momento del escaneo.")

    local rows = {}
    for state, cap in pairs(live.by_status) do
      rows[#rows + 1] = { state = state, cap = cap, n = live.count_status[state] or 0 }
    end
    table.sort(rows, function(a, b) return a.cap > b.cap end)
    local out = {}
    for _, r in ipairs(rows) do
      out[#out + 1] = { STATE_ES[r.state] or r.state, r.n, fmt(r.cap, 1), fmt(100 * r.cap / math.max(live.cap, 1e-9), 0) .. " %" }
    end
    add_text(c, "Máquinas por estado", { bold = true })
    add_text(c, "Capacidad = suma de velocidades de crafteo de las máquinas en ese estado.", { color = COLOR.dim })
    add_grid(c, { "Estado", "Máquinas", "Capacidad", "% capacidad" }, out)

    if live.rates then
      add_text(c, string.format("Producción y consumo recientes (ud/s, ventana de %.0f s)", live.rates.window), { bold = true })
      add_text(c, "Solo los ítems con más movimiento; sirve para ver el ritmo real de la fábrica.", { color = COLOR.dim })
      local pr = {}
      for i = 1, math.max(#live.rates.produced, #live.rates.consumed) do
        local prod, cons = live.rates.produced[i], live.rates.consumed[i]
        pr[#pr + 1] = { prod and prod[1] or "", prod and fmt(prod[2], 2) or "", cons and cons[1] or "", cons and fmt(cons[2], 2) or "" }
      end
      add_grid(c, { "Más producido", "ud/s", "Más consumido", "ud/s" }, pr)
    else
      add_text(c, "Aún no hay historial de producción (se muestrea cada 30 s; espera un par de minutos).", { color = COLOR.dim })
    end

    local idle = {}
    for name, r in pairs(live.recipes) do
      local stopped = r.cap - r.working
      if stopped > 0.01 then idle[#idle + 1] = { name = name, r = r, stopped = stopped } end
    end
    table.sort(idle, function(a, b) return a.stopped > b.stopped end)
    local irows = {}
    for i = 1, math.min(8, #idle) do
      local e = idle[i]
      irows[#irows + 1] = { e.name, e.r.n, fmt(e.r.cap, 1), fmt(100 * e.r.working / e.r.cap, 0) .. " %", main_cause(e.r) }
    end
    if #irows > 0 then
      add_text(c, "Recetas con más capacidad parada", { bold = true })
      add_text(c, "Capacidad parada = capacidad instalada que no está trabajando ahora.", { color = COLOR.dim })
      add_grid(c, { "Receta", "Máq.", "Capacidad", "Trabajando", "Causa principal" }, irows)
    end

    local crow = {}
    for name, g in pairs(live.chests) do
      local used = g.slots > 0 and (1 - g.empty / g.slots) or 0
      crow[#crow + 1] = { name, g.count, string.format("%d / %d", g.slots - g.empty, g.slots), fmt(100 * used, 0) .. " %" }
    end
    table.sort(crow, function(a, b) return a[1] < b[1] end)
    if #crow > 0 then
      add_text(c, "Cofres (normales y logísticos)", { bold = true })
      add_grid(c, { "Tipo", "Cantidad", "Huecos usados", "% lleno" }, crow)
    end
  end
end

-- ---------------------------------------------------------------- DIAGNÓSTICO
local function quick_findings(live)
  local out = {}
  for name, r in pairs(live.recipes) do
    if r.cap > 0 then
      local en, bl, sh = r.energy / r.cap, r.blocked / r.cap, r.shortage / r.cap
      if en >= 0.3 then
        out[#out + 1] = { sev = "alta", w = r.cap, text = string.format("%s: %.0f %% de su capacidad sin energía/combustible.", name, en * 100) }
      elseif sh >= 0.5 then
        out[#out + 1] = { sev = "media", w = r.cap, text = string.format("%s: %.0f %% de su capacidad sin ingredientes (la causa raíz sale en el análisis completo).", name, sh * 100) }
      elseif bl >= 0.5 then
        out[#out + 1] = { sev = "info", w = r.cap, text = string.format("%s: %.0f %% con la salida llena (produce más de lo que se retira).", name, bl * 100) }
      end
    end
  end
  table.sort(out, function(a, b)
    if a.sev ~= b.sev then return SEV_RANK[a.sev] < SEV_RANK[b.sev] end
    return a.w > b.w
  end)
  return out
end

local function render_diag(c)
  c.clear()
  add_text(c, "Diagnóstico: qué está frenando la fábrica", { large = true, color = COLOR.head })
  add_text(c, "Primero los estados de las máquinas (rápido); después, las causas raíz con evidencia numérica.", { color = COLOR.dim })
  add_text(c, "Prioridad: ALTA = actuar pronto; MEDIA = vigilar; INFO = contexto.", { color = COLOR.dim })

  local live = storage.live
  if not live then
    add_text(c, "Todavía no hay datos. Pulsa «Actualizar datos» para recolectar la fábrica.", { color = COLOR.dim })
  else
    add_section(c, "Vistazo rápido por estados", "Solo mira cómo están las máquinas; no necesita el análisis completo.")
    local q = quick_findings(live)
    if #q == 0 then add_text(c, "Ningún proceso destaca por estados (energía, ingredientes o salida llena).", { color = COLOR.ok }) end
    for i = 1, math.min(15, #q) do
      add_text(c, "[" .. SEV_ES[q[i].sev] .. "] " .. q[i].text, { color = COLOR[q[i].sev] })
    end
    if #q > 15 then add_text(c, string.format("... y %d más.", #q - 15), { color = COLOR.dim }) end
  end

  add_section(c, "Diagnóstico completo", "Causas raíz, evidencia y cadenas de causa y efecto.")
  local p = storage.payload
  if not p or not p.diag then
    add_text(c, NO_ANALYSIS, { color = COLOR.dim })
    return
  end
  add_text(c, "Análisis del tick " .. int(p.tick) .. " (" .. age_text(p.tick) .. ").", { color = COLOR.dim })
  for _, n in ipairs(p.diag.notes or {}) do add_text(c, "Aviso: " .. n, { color = COLOR.dim }) end
  local any = false
  for _, cat in ipairs(CAT_ORDER) do
    local group = {}
    for _, f in ipairs(p.diag.findings or {}) do
      if f.c == cat then group[#group + 1] = f end
    end
    if #group > 0 then
      any = true
      add_text(c, CAT_TITLE[cat] .. " (" .. #group .. ")", { bold = true, color = COLOR.head })
      for _, f in ipairs(group) do
        local sev = SEV_ES[f.s] or string.upper(tostring(f.s or "info"))
        local col = COLOR[f.s] or COLOR.info
        add_text(c, "[" .. sev .. "] " .. tostring(f.t), { bold = true, color = col })
        add_text(c, tostring(f.x), { color = col })
        for _, e in ipairs(f.e or {}) do add_text(c, "  - " .. tostring(e), { color = COLOR.dim, indent = 18 }) end
      end
    end
  end
  if not any then add_text(c, "Sin hallazgos con los datos disponibles.", { color = COLOR.ok }) end
  if (p.diag.omitted or 0) > 0 then
    add_text(c, string.format("(%d hallazgos menos importantes omitidos para acotar el tamaño de la lista.)", int(p.diag.omitted)), { color = COLOR.dim })
  end
  if p.diag.chains and #p.diag.chains > 0 then
    add_text(c, "Cadenas de causa y efecto", { bold = true, color = COLOR.head })
    add_text(c, "Se leen de izquierda a derecha: lo que falta -> lo que lo provoca -> causa raíz.", { color = COLOR.dim })
    for _, ch in ipairs(p.diag.chains) do add_text(c, "  " .. tostring(ch), { color = COLOR.media }) end
  end
end

-- ---------------------------------------------------------------- ESTRUCTURA (SVD)
local function render_svd(c)
  c.clear()
  add_text(c, "Estructura de la fábrica (SVD)", { large = true, color = COLOR.head })
  add_text(c, "La SVD descompone la matriz de producción A = U·Σ·Vᵀ. No dice qué está roto: dice cuántos procesos son independientes, qué direcciones dominan y dónde hay redundancia.", { color = COLOR.dim })

  local p = storage.payload
  if not p or not p.svd then
    add_text(c, NO_ANALYSIS, { color = COLOR.dim })
    return
  end
  local s = p.svd
  add_text(c, "Análisis del tick " .. int(p.tick) .. " (" .. age_text(p.tick) .. ").", { color = COLOR.dim })

  add_section(c, "En palabras simples", "Lo que se puede concluir sin mirar los números.")
  for _, line in ipairs(s.reading or {}) do add_text(c, "  - " .. line) end

  add_section(c, "Números clave", "Las magnitudes que resumen la estructura.")
  add_grid(c, { "Magnitud", "Valor", "Qué significa" }, {
    { "Dimensión de A (ítems x procesos)", string.format("%d x %d", int(s.m), int(s.n)), "tamaño del problema" },
    { "Rango numérico", string.format("%d de %d", int(s.rank), math.min(int(s.m), int(s.n))), "procesos linealmente independientes" },
    { "Umbral numérico", string.format("%.2e", s.tol or 0), "por debajo de esto, un valor singular cuenta como cero" },
    { "Condicionamiento sin escalar", fmt(s.cond, 1), "depende de las unidades; solo orientativo" },
    { "Condicionamiento equilibrado (el fiable)", fmt(s.cond_scaled, 1), "cuánto amplifica errores; más bajo es mejor" },
    { "Componentes para el 95 % de la energía", int(s.k95), "direcciones que explican casi toda la fábrica" },
    { "Dimensión del núcleo de A (dependencias entre procesos)", int(s.null_dim), "combinaciones de procesos con efecto neto cero" },
  })

  add_section(c, "Valores singulares", "Cuanto más rápido caen, más se puede resumir la fábrica en pocas direcciones.")
  local sv = s.sv or {}
  if #sv == 0 then
    add_text(c, "No hay valores singulares disponibles.", { color = COLOR.dim })
  else
    local total = 0
    for _, v in ipairs(sv) do total = total + v * v end
    local rows = {}
    for i = 1, math.min(6, #sv) do
      local v = sv[i]
      rows[#rows + 1] = { "s" .. i, string.format("%.3f", v), total > 0 and string.format("%.1f %%", 100 * v * v / total) or "-" }
    end
    add_grid(c, { "Componente", "Valor", "Energía" }, rows)
    local all = {}
    for _, v in ipairs(sv) do all[#all + 1] = string.format("%.3f", v) end
    add_text(c, "Todos los valores: " .. table.concat(all, "  "), { color = COLOR.info })
  end

  add_section(c, "Componentes principales", "Cada componente agrupa ítems y procesos que suben o bajan juntos.")
  local comps = s.comps or {}
  if #comps == 0 then
    add_text(c, "No hay componentes disponibles.", { color = COLOR.dim })
  else
    for _, comp in ipairs(comps) do
      add_text(c, string.format("Componente %d: s = %.3f (%.1f %% de la energía)", int(comp.k), comp.sigma, 100 * comp.energy),
        { bold = true, color = COLOR.head })
      local it, pr = {}, {}
      for _, x in ipairs(comp.items or {}) do it[#it + 1] = string.format("%s (%+.2f)", x[1], x[2]) end
      for _, x in ipairs(comp.procs or {}) do pr[#pr + 1] = string.format("%s (%+.2f)", x[1], x[2]) end
      add_text(c, "Ítems: " .. table.concat(it, ", "), { indent = 18 })
      add_text(c, "Procesos: " .. table.concat(pr, ", "), { indent = 18 })
    end
  end

  add_section(c, "Dependencias entre procesos (núcleo de A)", "Si hay dependencias, puedes cambiar esos procesos entre sí sin alterar el balance neto; suele indicar rutas alternativas o ciclos.")
  if #(s.deps or {}) == 0 then
    add_text(c, "Ninguna: los procesos son linealmente independientes.", { color = COLOR.ok })
  else
    for _, d in ipairs(s.deps) do add_text(c, d, { color = COLOR.media, indent = 18 }) end
  end

  add_section(c, "Glosario rápido", "Para leer el resto de la pestaña sin perderte.")
  add_grid(c, { "Término", "Qué es" }, {
    { "Rango", "número de procesos que aportan algo distinto; si es menor que el total, hay dependencias" },
    { "Condicionamiento", "sensibilidad de la solución a pequeños errores; valores altos = solución frágil" },
    { "Núcleo", "combinaciones de procesos que no cambian el balance neto de la fábrica" },
    { "Componente", "dirección dominante de producción/consumo: qué ítems y procesos se mueven juntos" },
  }, { width = 180, last_width = 520 })
end

-- ---------------------------------------------------------------- OPTIMIZACIÓN
local function build_opt_form(c)
  local form = storage.opt_form or {}
  add_text(c, "Plan de mejora", { large = true, color = COLOR.head })
  add_text(c, "Elige un producto y un modo. «Maximizar» calcula lo máximo que puedes producir con la capacidad y las materias primas actuales. «Alcanzar objetivo» calcula cuántas máquinas faltan para llegar a una tasa concreta.", { color = COLOR.dim })
  add_text(c, "El cálculo se hace dentro del juego y se reparte en ticks.", { color = COLOR.dim })

  add_text(c, "1. Producto", { bold = true })
  local row = c.add{ type = "flow", direction = "horizontal" }
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = 8
  row.add{ type = "label", caption = "Producto:" }
  local picker = row.add{ type = "choose-elem-button", name = "factorysvd_opt_item", elem_type = "item" }
  if form.item then picker.elem_value = form.item end
  add_text(c, "Elige el ítem que quieres producir más o para el que quieres fijar un objetivo.", { color = COLOR.dim })

  add_text(c, "2. Objetivo (solo para «Alcanzar objetivo»)", { bold = true })
  local row2 = c.add{ type = "flow", direction = "horizontal" }
  row2.style.vertical_align = "center"
  row2.style.horizontal_spacing = 8
  row2.add{ type = "label", caption = "Tasa objetivo:" }
  local tf = row2.add{ type = "textfield", name = "factorysvd_opt_rate", text = form.rate or "", numeric = true,
    allow_decimal = true, allow_negative = false }
  tf.style.width = 90
  row2.add{ type = "label", caption = "ud/s" }
  add_text(c, "Ejemplo: 3 significa «quiero producir 3 unidades por segundo».", { color = COLOR.dim })

  add_text(c, "3. Materias primas", { bold = true })
  c.add{ type = "checkbox", name = "factorysvd_opt_limit", caption = "Limitar las materias primas a lo que llega ahora (recomendado)", state = (form.limit ~= false) }
  add_text(c, "Si lo desmarcas, el plan supone que puedes conseguir materia prima ilimitada; sirve para ver el potencial teórico.", { color = COLOR.dim })

  local brow = c.add{ type = "flow", direction = "horizontal" }
  brow.style.horizontal_spacing = 8
  local bmax = brow.add{ type = "button", name = "factorysvd_opt_max", caption = "Maximizar producción" }
  bmax.tooltip = "Calcula la producción máxima posible con la capacidad y las materias primas actuales."
  local btar = brow.add{ type = "button", name = "factorysvd_opt_target", caption = "Alcanzar objetivo" }
  btar.tooltip = "Calcula la ampliación mínima para llegar a la tasa objetivo."
end

local function render_opt(c)
  c.clear()
  build_opt_form(c)
  local p = storage.payload
  if not p then
    add_text(c, NO_ANALYSIS, { color = COLOR.dim })
    return
  end
  if not p.opt or #p.opt == 0 then
    add_text(c, "Todavía no has pedido ningún plan: elige un producto y pulsa uno de los botones de arriba.", { color = COLOR.dim })
    return
  end

  add_section(c, "Resultado del plan", "Del análisis del tick " .. int(p.tick) .. " (" .. age_text(p.tick) .. ").")
  for _, b in ipairs(p.opt) do
    c.add{ type = "line" }
    add_text(c, tostring(b.title), { bold = true, color = COLOR.head })
    if not b.ok then
      add_text(c, "NO FACTIBLE (" .. tostring(b.status) .. ")", { bold = true, color = COLOR.alta })
      add_text(c, tostring(b.msg or ""), { color = COLOR.alta })
      add_text(c, "No se propone ninguna configuración: violaría recursos o capacidad. Prueba a desmarcar el límite de materias primas o baja el objetivo.", { color = COLOR.dim })
    else
      add_text(c, string.format("FACTIBLE - verificado contra todas las restricciones (violación máxima %.1e).", b.violation or 0),
        { bold = true, color = COLOR.ok })
      if b.kind == "target" then
        add_text(c, string.format("Ampliación mínima necesaria: %.2f unidades de velocidad en total.", b.objective or 0))
      elseif b.kind == "max" then
        add_text(c, string.format("Producción máxima alcanzable: %.3f ud/s (por unidad de peso del objetivo).", b.objective or 0))
      end
      for _, lv in ipairs(b.levels or {}) do
        add_text(c, "Producción de " .. tostring(lv.item), { bold = true })
        add_grid(c, { "Nivel", "ud/s", "Qué es" }, {
          { "Teórica", fmt(lv.theoretical, 3), "todas las máquinas al 100 %" },
          { "Máxima posible", fmt(lv.max_possible, 3), "capacidad + materias primas" },
          { "Real observada", fmt(lv.observed, 3), "estadísticas de producción" },
          { "Ahora mismo", fmt(lv.snapshot, 3), "foto del instante" },
          { "Recomendada / objetivo", fmt(lv.recommended, 3), "lo que propone el plan" },
        })
      end
      if b.machines and #b.machines > 0 then
        add_text(c, "Máquinas adicionales", { bold = true, color = COLOR.head })
        add_text(c, "Del tipo más rápido que ya tienes en cada proceso.", { color = COLOR.dim })
        for _, m in ipairs(b.machines) do
          add_text(c, string.format("+ %d máquina(s) para %s (%.2f unidades de velocidad; tipos actuales: %s)",
            int(m.n), tostring(m.p), m.uv or 0, tostring(m.kinds)), { color = COLOR.media, indent = 18 })
        end
      elseif b.kind == "target" then
        add_text(c, "La capacidad actual basta: no hacen falta máquinas adicionales.", { color = COLOR.ok })
      end
      if b.rows and #b.rows > 0 then
        add_text(c, "Cambios por proceso", { bold = true, color = COLOR.head })
        add_text(c, "Ahora = capacidad trabajando en la foto; Recom. = actividad propuesta; Ampliar = unidades de velocidad nuevas.", { color = COLOR.dim })
        local rows = {}
        for _, r in ipairs(b.rows) do
          rows[#rows + 1] = { r.process, fmt(r.cap, 1), fmt(r.now, 2), fmt(r.rec, 2), string.format("%+.2f", r.delta or 0),
            (r.add or 0) > 0 and ("+" .. fmt(r.add, 2)) or "", r.why }
        end
        add_grid(c, { "Proceso", "Cap.", "Ahora", "Recom.", "Dif.", "Ampliar", "Motivo" }, rows)
      end
      if b.binding and #b.binding > 0 then
        add_text(c, "Qué limita la solución (precio sombra)", { bold = true, color = COLOR.head })
        add_text(c, "Si relajaras una unidad de esa restricción, el objetivo mejoraría aproximadamente lo que indica la cifra.", { color = COLOR.dim })
        for _, x in ipairs(b.binding) do
          local kind = (x.type == "item") and "recurso" or "capacidad"
          add_text(c, string.format("%s: %s (%.4f)", kind, tostring(x.name), x.v or 0), { color = COLOR.info, indent = 18 })
        end
      end
      add_text(c, "Un proceso a 0 significa «no hace falta para este objetivo», no «apágalo»: puede fabricar otros productos que necesitas.", { color = COLOR.dim })
    end
  end
end

-- ---------------------------------------------------------------- AVANZADO
local function payload_status_text()
  local p = storage.payload
  if not p then return "No hay análisis todavía." end
  return string.format("Análisis del tick %d (%s, %s). %d hallazgos, %d bloque(s) de optimización.",
    int(p.tick), age_text(p.tick), (p.source == "lua") and "calculado en el juego" or "importado de Python",
    #((p.diag or {}).findings or {}), #(p.opt or {}))
end

local function build_data(c)
  add_text(c, "Cómo funciona el modo automático", { large = true, color = COLOR.head })
  add_text(c, "No hace falta pegar nada ni usar programas externos. Al pulsar «Actualizar datos» (o automáticamente cada N minutos, ajuste «FactorySVD: análisis automático» en Ajustes > Mods > Por partida) el mod recolecta la fábrica y calcula dentro del juego el SVD, la actividad real y el diagnóstico. La optimización se pide desde su pestaña.")
  add_text(c, "1. Pulsa «Actualizar datos» o espera el análisis automático.")
  add_text(c, "2. Mira el Resumen y el Diagnóstico.")
  add_text(c, "3. Si quieres un plan, elige un producto en Optimización.")
  add_text(c, "El cálculo se reparte en ticks: el juego no se bloquea. Las tasas observadas y la eficiencia necesitan unos minutos de historial (se muestrea cada 30 s y se guarda en la partida).", { color = COLOR.dim })

  c.add{ type = "line" }
  add_text(c, "Avanzado: cargar un análisis del motor Python externo", { bold = true, color = COLOR.head })
  add_text(c, "Solo si quieres usar el motor Python (más análisis y experimentos). Activa «escribir también export.json» en los ajustes, ejecuta:", { color = COLOR.dim })
  add_text(c, "  " .. PY_HINT, { color = COLOR.info })
  add_text(c, "y pega aquí la línea de texto que imprime. El panel usará ese análisis como si lo hubiera calculado el juego.", { color = COLOR.dim })
  local box = c.add{ type = "text-box", name = "factorysvd_paste", text = "" }
  box.word_wrap = true
  box.style.width = 700
  box.style.height = 90
  local row = c.add{ type = "flow", direction = "horizontal" }
  row.style.horizontal_spacing = 8
  row.add{ type = "button", name = "factorysvd_apply", caption = "Aplicar análisis" }
  row.add{ type = "button", name = "factorysvd_clear", caption = "Borrar análisis" }
  local st = c.add{ type = "label", name = "factorysvd_payload_status", caption = payload_status_text() }
  st.style.single_line = false
  st.style.maximal_width = 700
end

-- ---------------------------------------------------------------- ventana
local TABS = {
  { id = "resumen", caption = "Resumen", tooltip = "Estado general y qué mirar primero." },
  { id = "diag", caption = "Diagnóstico", tooltip = "Problemas, causas raíz y evidencia." },
  { id = "svd", caption = "Estructura (SVD)", tooltip = "Cuántos procesos son independientes y qué direcciones dominan." },
  { id = "opt", caption = "Optimización", tooltip = "Producción máxima o ampliación mínima para un objetivo." },
  { id = "datos", caption = "Avanzado", tooltip = "Cómo funciona y cómo cargar un análisis del motor Python." },
}

local function frame_of(player)
  return player.gui.screen[FRAME]
end

local function tab_content(player, id)
  local frame = frame_of(player)
  if not frame then return nil end
  return frame.factorysvd_tabs["factorysvd_c_" .. id]
end

function M.set_status(player, caption)
  local frame = frame_of(player)
  if frame then frame.factorysvd_bottom.factorysvd_status.caption = caption end
end

function M.refresh(player)
  local frame = frame_of(player)
  if not frame then return end
  local header = frame.factorysvd_header
  if header and header.factorysvd_header_status then
    local text, color = freshness()
    header.factorysvd_header_status.caption = text
    header.factorysvd_header_status.style.font_color = color
  end
  render_summary(tab_content(player, "resumen"))
  render_diag(tab_content(player, "diag"))
  render_svd(tab_content(player, "svd"))
  render_opt(tab_content(player, "opt"))
  local datos = tab_content(player, "datos")
  if datos and datos.factorysvd_payload_status then datos.factorysvd_payload_status.caption = payload_status_text() end
end

function M.open(player)
  local screen = player.gui.screen
  if screen[FRAME] then screen[FRAME].destroy() end
  local frame = screen.add{ type = "frame", name = FRAME, direction = "vertical" }
  frame.auto_center = true

  local bar = frame.add{ type = "flow", name = "factorysvd_bar", direction = "horizontal" }
  bar.drag_target = frame
  bar.style.horizontal_spacing = 8
  local title = bar.add{ type = "label", caption = "FactorySVD - análisis de la fábrica", style = "frame_title" }
  title.ignored_by_interaction = true
  local filler = bar.add{ type = "empty-widget", style = "draggable_space_header" }
  filler.style.horizontally_stretchable = true
  filler.style.height = 24
  filler.ignored_by_interaction = true
  bar.add{ type = "sprite-button", name = "factorysvd_close", style = "frame_action_button",
    sprite = "utility/close_white", hovered_sprite = "utility/close_black", clicked_sprite = "utility/close_black" }

  local head = frame.add{ type = "flow", name = "factorysvd_header", direction = "horizontal" }
  head.style.vertical_align = "center"
  head.style.horizontal_spacing = 10
  local hs = head.add{ type = "label", name = "factorysvd_header_status", caption = "" }
  hs.style.font = "default-bold"
  hs.style.font_color = COLOR.dim
  local spacer = head.add{ type = "empty-widget" }
  spacer.style.horizontally_stretchable = true
  local hint = head.add{ type = "label", caption = "Todo se calcula dentro del juego" }
  hint.style.font_color = COLOR.dim

  local guide = frame.add{ type = "label", caption = "1) Pulsa «Actualizar datos»   2) Revisa Resumen y Diagnóstico   3) Pide un plan en Optimización" }
  guide.style.single_line = false
  guide.style.maximal_width = 760
  guide.style.font_color = COLOR.dim

  local tabbed = frame.add{ type = "tabbed-pane", name = "factorysvd_tabs" }
  for _, def in ipairs(TABS) do
    local tab = tabbed.add{ type = "tab", caption = def.caption }
    if def.tooltip then tab.tooltip = def.tooltip end
    local content = tabbed.add{ type = "scroll-pane", name = "factorysvd_c_" .. def.id, direction = "vertical",
      horizontal_scroll_policy = "never" }
    content.style.minimal_width = 760
    content.style.maximal_width = 760
    content.style.minimal_height = 430
    content.style.maximal_height = 540
    tabbed.add_tab(tab, content)
  end
  tabbed.selected_tab_index = 1
  build_data(tabbed.factorysvd_c_datos)

  local bottom = frame.add{ type = "flow", name = "factorysvd_bottom", direction = "horizontal" }
  bottom.style.vertical_align = "center"
  bottom.style.horizontal_spacing = 8
  local refresh = bottom.add{ type = "button", name = "factorysvd_refresh", caption = "Actualizar datos" }
  refresh.tooltip = "Recolecta la fábrica y recalcula el análisis. Se reparte en ticks y no bloquea el juego."
  local pb = bottom.add{ type = "progressbar", name = "factorysvd_progress", value = 0 }
  pb.style.horizontally_stretchable = true
  local st = bottom.add{ type = "label", name = "factorysvd_status", caption = "" }
  st.style.font_color = COLOR.dim

  M.refresh(player)
  player.opened = frame
end

function M.close(player)
  local frame = frame_of(player)
  if frame then frame.destroy() end
end

function M.toggle(player)
  if frame_of(player) then M.close(player) else M.open(player) end
end

function M.ensure_button(player)
  local flow = mod_gui.get_button_flow(player)
  if not flow.factorysvd_toggle then
    flow.add{ type = "button", name = "factorysvd_toggle", caption = "SVD", style = mod_gui.button_style,
      tooltip = "FactorySVD: análisis de la fábrica (Ctrl+Mayús+F)" }
  end
end

--- Progreso (0..1) y mensaje del trabajo en curso, en todas las ventanas abiertas.
function M.set_progress(fraction, caption)
  for _, player in pairs(game.players) do
    local frame = frame_of(player)
    if frame then
      local bottom = frame.factorysvd_bottom
      bottom.factorysvd_progress.value = math.max(0, math.min(1, fraction))
      bottom.factorysvd_status.caption = caption or ""
    end
  end
end

--- Fin de un análisis u optimización: redibuja todas las ventanas abiertas.
function M.on_analysis_finished()
  for _, player in pairs(game.players) do
    if frame_of(player) then M.refresh(player) end
  end
end

--- Lee el cuadro de texto, decodifica el JSON y guarda el análisis.
function M.apply_payload(player)
  local datos = tab_content(player, "datos")
  if not datos then return end
  local raw = datos.factorysvd_paste.text
  if not raw or raw:match("^%s*$") then
    M.set_status(player, "El cuadro está vacío: pega el texto generado por Python.")
    return
  end
  local ok, data = pcall(helpers.json_to_table, raw)
  if not ok or type(data) ~= "table" then
    M.set_status(player, "JSON inválido (¿se cortó al copiar o pegar?). Genera el texto de nuevo.")
    return
  end
  if data.v ~= 1 or type(data.svd) ~= "table" or type(data.summary) ~= "table" or type(data.diag) ~= "table" then
    M.set_status(player, "El texto no es un análisis de FactorySVD v1 (¿versión distinta del motor?).")
    return
  end
  data.source = data.source or "python"
  storage.payload = data
  datos.factorysvd_paste.text = ""
  M.refresh(player)
  M.set_status(player, "Análisis cargado correctamente.")
end

function M.clear_payload(player)
  storage.payload = nil
  M.refresh(player)
  M.set_status(player, "Análisis borrado.")
end

return M
