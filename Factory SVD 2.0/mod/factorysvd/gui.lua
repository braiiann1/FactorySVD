-- FactorySVD · gui.lua  (Factorio 2.1)
-- Panel con pestañas: RESUMEN, DIAGNÓSTICO, ESTRUCTURA (SVD), OPTIMIZACIÓN y AVANZADO.
-- Todo se calcula DENTRO del mod (engine.lua / optimize.lua), sin Python: la recolección lanza el análisis
-- (SVD, actividad real, diagnóstico) y la optimización se pide desde el formulario de la pestaña correspondiente.
-- storage.payload (esquema v1) es lo que se dibuja; opcionalmente se puede sustituir pegando un análisis
-- generado con el motor Python externo (pestaña AVANZADO).
--
-- Los textos de la interfaz y del análisis son LocalisedStrings: viven en locale/en/locale.cfg (principal y
-- fallback) y locale/es/locale.cfg. Factorio elige el idioma de cada jugador; si falta una clave, usa el inglés.

local mod_gui = require("mod-gui")
local I = require("i18n")

local M = {}

local FRAME = "factorysvd_frame"
local COLOR = {
  alta = { r = 1.0, g = 0.4, b = 0.4 }, media = { r = 1.0, g = 0.8, b = 0.3 }, info = { r = 0.7, g = 0.85, b = 1.0 },
  dim = { r = 0.7, g = 0.7, b = 0.7 }, ok = { r = 0.5, g = 0.9, b = 0.5 }, head = { r = 1.0, g = 0.9, b = 0.6 },
}
local SEV_RANK = { alta = 1, media = 2, info = 3 }
local SEV_KEY = { alta = "gui.sev_high", media = "gui.sev_medium", info = "gui.sev_info" }
local CAT_ORDER = { "cuello_de_botella", "recurso_insuficiente", "logistica", "infrautilizada", "desequilibrio", "capacidad", "eficiencia" }
local CAT_KEY = {
  cuello_de_botella = "cat.bottleneck", recurso_insuficiente = "cat.insufficient", logistica = "cat.logistics",
  infrautilizada = "cat.underused", desequilibrio = "cat.imbalance", capacidad = "cat.capacity", eficiencia = "cat.efficiency",
}
local NO_ANALYSIS = I.s("gui.no_analysis")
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
      local cell = row[i]
      if cell == nil then cell = "" end
      if type(cell) ~= "table" then cell = tostring(cell) end
      local l = t.add{ type = "label", caption = cell }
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
  if type(tick) ~= "number" then return I.s("gui.age_unknown") end
  return I.s("gui.age_minutes", string.format("%.1f", (game.tick - tick) / 3600))
end

local function freshness()
  local p = storage.payload
  if not p then return I.s("gui.fresh_none"), COLOR.dim end
  local tick = tonumber(p.tick) or game.tick
  local mins = (game.tick - tick) / 3600
  if mins < 1 then return I.s("gui.fresh_now"), COLOR.ok end
  if mins >= 10 then return I.s("gui.fresh_stale", string.format("%.0f", mins)), COLOR.media end
  return I.s("gui.fresh_min", string.format("%.0f", mins)), COLOR.ok
end

local function source_text(p)
  return I.s((p and p.source == "lua") and "gui.source_lua" or "gui.source_python")
end

local function cause_text(kind)
  return I.cause(kind)
end

local function cat_title(cat)
  local key = CAT_KEY[cat]
  if key then return I.s(key) end
  return tostring(cat)
end

local function main_cause(r)
  local other = r.cap - r.working - r.shortage - r.blocked - r.energy
  local best, key = r.shortage, "state.missing"
  if r.blocked > best then best, key = r.blocked, "state.blocked" end
  if r.energy > best then best, key = r.energy, "state.energy" end
  if other > best then key = "state.other" end
  return I.s(key)
end

-- ---------------------------------------------------------------- RESUMEN
local function render_summary(c)
  c.clear()
  local live = storage.live
  local p = storage.payload

  add_text(c, I.s("summary.title"), { large = true, color = COLOR.head })
  add_text(c, I.s("summary.hint"), { color = COLOR.dim })

  if live then
    local share = live.cap > 0 and live.working / live.cap or 0
    local eff = p and p.summary and p.summary.efficiency
    local n_alta = p and p.summary and int(p.summary.n_alta) or 0
    local share_color = share >= 0.85 and COLOR.ok or (share >= 0.5 and COLOR.media or COLOR.alta)
    local eff_color = COLOR.dim
    if eff then eff_color = eff >= 0.85 and COLOR.ok or (eff >= 0.5 and COLOR.media or COLOR.alta) end
    add_kpi_row(c, {
      { tostring(int(live.machines)), I.s("summary.kpi_machines"), COLOR.head },
      { string.format("%.0f %%", share * 100), I.s("summary.kpi_share"), share_color },
      { eff and string.format("%.0f %%", eff * 100) or "-", I.s("summary.kpi_efficiency"), eff_color },
      { tostring(n_alta), I.s("summary.kpi_high"), n_alta > 0 and COLOR.alta or COLOR.ok },
    })
    add_text(c, I.s("summary.snapshot", age_text(live.tick), tostring(live.machines), fmt(live.cap, 1)), { color = COLOR.dim })
    add_progress(c, share)
    add_text(c, I.s("summary.share", string.format("%.0f", share * 100)), { color = COLOR.dim })
  else
    add_text(c, I.s("gui.no_data"), { color = COLOR.dim })
  end

  add_section(c, I.s("summary.section_focus"), I.s("summary.section_focus_hint"))
  if p then
    local s = p.summary or {}
    if (s.n_alta or 0) > 0 then
      add_text(c, I.s("summary.high_findings", tostring(int(s.n_alta))), { color = COLOR.alta })
    else
      add_text(c, I.s("summary.no_high"), { color = COLOR.ok })
    end
    if s.causes and #s.causes > 0 then
      add_text(c, I.s("summary.limiting"), { bold = true })
      for _, cause in ipairs(s.causes) do
        add_text(c, I.s("summary.cause_line", tostring(cause[1]), cause_text(cause[2])), { color = COLOR.media })
      end
    else
      add_text(c, I.s("summary.no_limiting"), { color = COLOR.dim })
    end
    if s.efficiency then
      add_text(c, I.s("summary.efficiency", string.format("%.1f", s.efficiency * 100)))
    else
      add_text(c, I.s("summary.no_efficiency"), { color = COLOR.dim })
    end
    add_text(c, I.s("summary.model", tostring(int(s.processes)), tostring(int(s.items)),
      tostring(int(s.n_alta)), tostring(int(s.n_media)), tostring(int(s.n_info))), { color = COLOR.dim })
    add_text(c, I.s("gui.tick_source", tostring(int(p.tick)), age_text(p.tick), source_text(p)), { color = COLOR.dim })
  else
    add_text(c, NO_ANALYSIS, { color = COLOR.dim })
  end

  if live then
    add_section(c, I.s("summary.section_detail"), I.s("summary.section_detail_hint"))

    local rows = {}
    for state, cap in pairs(live.by_status) do
      rows[#rows + 1] = { state = state, cap = cap, n = live.count_status[state] or 0 }
    end
    table.sort(rows, function(a, b) return a.cap > b.cap end)
    local out = {}
    for _, r in ipairs(rows) do
      out[#out + 1] = { I.state(r.state), r.n, fmt(r.cap, 1), fmt(100 * r.cap / math.max(live.cap, 1e-9), 0) .. " %" }
    end
    add_text(c, I.s("summary.by_state"), { bold = true })
    add_text(c, I.s("summary.by_state_hint"), { color = COLOR.dim })
    add_grid(c, { I.s("summary.col_state"), I.s("summary.col_machines"), I.s("summary.col_capacity"), I.s("summary.col_pct_capacity") }, out)

    if live.rates then
      add_text(c, I.s("summary.rates_title", string.format("%.0f", live.rates.window)), { bold = true })
      add_text(c, I.s("summary.rates_hint"), { color = COLOR.dim })
      local pr = {}
      for i = 1, math.max(#live.rates.produced, #live.rates.consumed) do
        local prod, cons = live.rates.produced[i], live.rates.consumed[i]
        pr[#pr + 1] = { prod and prod[1] or "", prod and fmt(prod[2], 2) or "", cons and cons[1] or "", cons and fmt(cons[2], 2) or "" }
      end
      add_grid(c, { I.s("summary.col_most_produced"), I.s("gui.unit_rate"), I.s("summary.col_most_consumed"), I.s("gui.unit_rate") }, pr)
    else
      add_text(c, I.s("summary.no_history"), { color = COLOR.dim })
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
      add_text(c, I.s("summary.idle_title"), { bold = true })
      add_text(c, I.s("summary.idle_hint"), { color = COLOR.dim })
      add_grid(c, { I.s("summary.col_recipe"), I.s("summary.col_machines_short"), I.s("summary.col_capacity"), I.s("summary.col_working"), I.s("summary.col_main_cause") }, irows)
    end

    local crow = {}
    for name, g in pairs(live.chests) do
      local used = g.slots > 0 and (1 - g.empty / g.slots) or 0
      crow[#crow + 1] = { name, g.count, string.format("%d / %d", g.slots - g.empty, g.slots), fmt(100 * used, 0) .. " %" }
    end
    table.sort(crow, function(a, b) return a[1] < b[1] end)
    if #crow > 0 then
      add_text(c, I.s("summary.chests_title"), { bold = true })
      add_grid(c, { I.s("summary.col_type"), I.s("summary.col_qty"), I.s("summary.col_slots_used"), I.s("summary.col_pct_full") }, crow)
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
        out[#out + 1] = { sev = "alta", w = r.cap, text = I.s("diag.quick_energy", name, string.format("%.0f", en * 100)) }
      elseif sh >= 0.5 then
        out[#out + 1] = { sev = "media", w = r.cap, text = I.s("diag.quick_shortage", name, string.format("%.0f", sh * 100)) }
      elseif bl >= 0.5 then
        out[#out + 1] = { sev = "info", w = r.cap, text = I.s("diag.quick_blocked", name, string.format("%.0f", bl * 100)) }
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
  add_text(c, I.s("diag.title"), { large = true, color = COLOR.head })
  add_text(c, I.s("diag.hint"), { color = COLOR.dim })
  add_text(c, I.s("diag.priority_hint"), { color = COLOR.dim })

  local live = storage.live
  if not live then
    add_text(c, I.s("diag.no_data"), { color = COLOR.dim })
  else
    add_section(c, I.s("diag.quick_section"), I.s("diag.quick_hint"))
    local q = quick_findings(live)
    if #q == 0 then add_text(c, I.s("diag.quick_none"), { color = COLOR.ok }) end
    for i = 1, math.min(15, #q) do
      add_text(c, I.s("diag.finding_title", I.s(SEV_KEY[q[i].sev]), q[i].text), { color = COLOR[q[i].sev] })
    end
    if #q > 15 then add_text(c, I.s("diag.more", tostring(#q - 15)), { color = COLOR.dim }) end
  end

  add_section(c, I.s("diag.full_section"), I.s("diag.full_hint"))
  local p = storage.payload
  if not p or not p.diag then
    add_text(c, NO_ANALYSIS, { color = COLOR.dim })
    return
  end
  add_text(c, I.s("gui.tick_age", tostring(int(p.tick)), age_text(p.tick)), { color = COLOR.dim })
  for _, n in ipairs(p.diag.notes or {}) do add_text(c, I.s("diag.note", I.d(n)), { color = COLOR.dim }) end
  local any = false
  for _, cat in ipairs(CAT_ORDER) do
    local group = {}
    for _, f in ipairs(p.diag.findings or {}) do
      if f.c == cat then group[#group + 1] = f end
    end
    if #group > 0 then
      any = true
      add_text(c, I.s("diag.group_title", cat_title(cat), tostring(#group)), { bold = true, color = COLOR.head })
      for _, f in ipairs(group) do
        local sev = I.s(SEV_KEY[f.s] or "gui.sev_info")
        local col = COLOR[f.s] or COLOR.info
        add_text(c, I.s("diag.finding_title", sev, I.d(f.t)), { bold = true, color = col })
        add_text(c, I.d(f.x), { color = col })
        for _, e in ipairs(f.e or {}) do add_text(c, I.s("gui.bullet", I.d(e)), { color = COLOR.dim, indent = 18 }) end
      end
    end
  end
  if not any then add_text(c, I.s("diag.no_findings"), { color = COLOR.ok }) end
  if (p.diag.omitted or 0) > 0 then
    add_text(c, I.s("diag.omitted", tostring(int(p.diag.omitted))), { color = COLOR.dim })
  end
  if p.diag.chains and #p.diag.chains > 0 then
    add_text(c, I.s("diag.chains_title"), { bold = true, color = COLOR.head })
    add_text(c, I.s("diag.chains_hint"), { color = COLOR.dim })
    for _, ch in ipairs(p.diag.chains) do add_text(c, I.s("gui.indent_line", I.d(ch)), { color = COLOR.media }) end
  end
end

-- ---------------------------------------------------------------- ESTRUCTURA (SVD)
local function render_svd(c)
  c.clear()
  add_text(c, I.s("svd.title"), { large = true, color = COLOR.head })
  add_text(c, I.s("svd.hint"), { color = COLOR.dim })

  local p = storage.payload
  if not p or not p.svd then
    add_text(c, NO_ANALYSIS, { color = COLOR.dim })
    return
  end
  local s = p.svd
  add_text(c, I.s("gui.tick_age", tostring(int(p.tick)), age_text(p.tick)), { color = COLOR.dim })

  add_section(c, I.s("svd.section_words"), I.s("svd.section_words_hint"))
  for _, line in ipairs(s.reading or {}) do add_text(c, I.s("gui.bullet", I.d(line))) end

  add_section(c, I.s("svd.section_numbers"), I.s("svd.section_numbers_hint"))
  add_grid(c, { I.s("svd.col_magnitude"), I.s("svd.col_value"), I.s("svd.col_meaning") }, {
    { I.s("svd.dim_label"), string.format("%d x %d", int(s.m), int(s.n)), I.s("svd.dim_desc") },
    { I.s("svd.rank_label"), I.s("svd.rank_value", tostring(int(s.rank)), tostring(math.min(int(s.m), int(s.n)))), I.s("svd.rank_desc") },
    { I.s("svd.tol_label"), string.format("%.2e", s.tol or 0), I.s("svd.tol_desc") },
    { I.s("svd.cond_label"), fmt(s.cond, 1), I.s("svd.cond_desc") },
    { I.s("svd.cond_scaled_label"), fmt(s.cond_scaled, 1), I.s("svd.cond_scaled_desc") },
    { I.s("svd.k95_label"), tostring(int(s.k95)), I.s("svd.k95_desc") },
    { I.s("svd.null_label"), tostring(int(s.null_dim)), I.s("svd.null_desc") },
  })

  add_section(c, I.s("svd.section_sv"), I.s("svd.section_sv_hint"))
  local sv = s.sv or {}
  if #sv == 0 then
    add_text(c, I.s("svd.no_sv"), { color = COLOR.dim })
  else
    local total = 0
    for _, v in ipairs(sv) do total = total + v * v end
    local rows = {}
    for i = 1, math.min(6, #sv) do
      local v = sv[i]
      rows[#rows + 1] = { "s" .. i, string.format("%.3f", v), total > 0 and string.format("%.1f %%", 100 * v * v / total) or "-" }
    end
    add_grid(c, { I.s("svd.col_component"), I.s("svd.col_value"), I.s("svd.col_energy") }, rows)
    local all = {}
    for _, v in ipairs(sv) do all[#all + 1] = string.format("%.3f", v) end
    add_text(c, I.s("svd.all_values", table.concat(all, "  ")), { color = COLOR.info })
  end

  add_section(c, I.s("svd.section_comps"), I.s("svd.section_comps_hint"))
  local comps = s.comps or {}
  if #comps == 0 then
    add_text(c, I.s("svd.no_comps"), { color = COLOR.dim })
  else
    for _, comp in ipairs(comps) do
      add_text(c, I.s("svd.comp_title", tostring(int(comp.k)), string.format("%.3f", comp.sigma), string.format("%.1f", 100 * comp.energy)),
        { bold = true, color = COLOR.head })
      local it, pr = {}, {}
      for _, x in ipairs(comp.items or {}) do it[#it + 1] = string.format("%s (%+.2f)", x[1], x[2]) end
      for _, x in ipairs(comp.procs or {}) do pr[#pr + 1] = string.format("%s (%+.2f)", x[1], x[2]) end
      add_text(c, I.s("svd.items_line", table.concat(it, ", ")), { indent = 18 })
      add_text(c, I.s("svd.procs_line", table.concat(pr, ", ")), { indent = 18 })
    end
  end

  add_section(c, I.s("svd.section_deps"), I.s("svd.section_deps_hint"))
  if #(s.deps or {}) == 0 then
    add_text(c, I.s("svd.no_deps"), { color = COLOR.ok })
  else
    for _, d in ipairs(s.deps) do add_text(c, I.d(d), { color = COLOR.media, indent = 18 }) end
  end

  add_section(c, I.s("svd.section_glossary"), I.s("svd.section_glossary_hint"))
  add_grid(c, { I.s("svd.col_term"), I.s("svd.col_what") }, {
    { I.s("svd.glossary_rank_term"), I.s("svd.glossary_rank_desc") },
    { I.s("svd.glossary_cond_term"), I.s("svd.glossary_cond_desc") },
    { I.s("svd.glossary_null_term"), I.s("svd.glossary_null_desc") },
    { I.s("svd.glossary_comp_term"), I.s("svd.glossary_comp_desc") },
  }, { width = 180, last_width = 520 })
end

-- ---------------------------------------------------------------- OPTIMIZACIÓN
local function build_opt_form(c)
  local form = storage.opt_form or {}
  add_text(c, I.s("opt.form_title"), { large = true, color = COLOR.head })
  add_text(c, I.s("opt.form_hint"), { color = COLOR.dim })
  add_text(c, I.s("opt.form_hint2"), { color = COLOR.dim })

  add_text(c, I.s("opt.step1"), { bold = true })
  local row = c.add{ type = "flow", direction = "horizontal" }
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = 8
  row.add{ type = "label", caption = I.s("opt.product") }
  local picker = row.add{ type = "choose-elem-button", name = "factorysvd_opt_item", elem_type = "item" }
  if form.item then picker.elem_value = form.item end
  add_text(c, I.s("opt.pick_item"), { color = COLOR.dim })

  add_text(c, I.s("opt.step2"), { bold = true })
  local row2 = c.add{ type = "flow", direction = "horizontal" }
  row2.style.vertical_align = "center"
  row2.style.horizontal_spacing = 8
  row2.add{ type = "label", caption = I.s("opt.target_rate") }
  local tf = row2.add{ type = "textfield", name = "factorysvd_opt_rate", text = form.rate or "", numeric = true,
    allow_decimal = true, allow_negative = false }
  tf.style.width = 90
  row2.add{ type = "label", caption = I.s("gui.unit_rate") }
  add_text(c, I.s("opt.rate_example"), { color = COLOR.dim })

  add_text(c, I.s("opt.step3"), { bold = true })
  c.add{ type = "checkbox", name = "factorysvd_opt_limit", caption = I.s("opt.limit"), state = (form.limit ~= false) }
  add_text(c, I.s("opt.limit_hint"), { color = COLOR.dim })

  local brow = c.add{ type = "flow", direction = "horizontal" }
  brow.style.horizontal_spacing = 8
  local bmax = brow.add{ type = "button", name = "factorysvd_opt_max", caption = I.s("opt.btn_max") }
  bmax.tooltip = I.s("opt.btn_max_tip")
  local btar = brow.add{ type = "button", name = "factorysvd_opt_target", caption = I.s("opt.btn_target") }
  btar.tooltip = I.s("opt.btn_target_tip")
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
    add_text(c, I.s("opt.no_plan"), { color = COLOR.dim })
    return
  end

  add_section(c, I.s("opt.result_section"), I.s("opt.result_hint", tostring(int(p.tick)), age_text(p.tick)))
  for _, b in ipairs(p.opt) do
    c.add{ type = "line" }
    add_text(c, I.d(b.title), { bold = true, color = COLOR.head })
    if not b.ok then
      add_text(c, I.s("opt.infeasible", tostring(b.status)), { bold = true, color = COLOR.alta })
      add_text(c, I.d(b.msg), { color = COLOR.alta })
      add_text(c, I.s("opt.infeasible_hint"), { color = COLOR.dim })
    else
      add_text(c, I.s("opt.feasible", string.format("%.1e", b.violation or 0)), { bold = true, color = COLOR.ok })
      if b.kind == "target" then
        add_text(c, I.s("opt.target_total", string.format("%.2f", b.objective or 0)))
      elseif b.kind == "max" then
        add_text(c, I.s("opt.max_total", string.format("%.3f", b.objective or 0)))
      end
      for _, lv in ipairs(b.levels or {}) do
        add_text(c, I.s("opt.production_of", tostring(lv.item)), { bold = true })
        add_grid(c, { I.s("opt.col_level"), I.s("gui.unit_rate"), I.s("opt.col_what") }, {
          { I.s("opt.level_theoretical"), fmt(lv.theoretical, 3), I.s("opt.level_theoretical_desc") },
          { I.s("opt.level_max"), fmt(lv.max_possible, 3), I.s("opt.level_max_desc") },
          { I.s("opt.level_observed"), fmt(lv.observed, 3), I.s("opt.level_observed_desc") },
          { I.s("opt.level_snapshot"), fmt(lv.snapshot, 3), I.s("opt.level_snapshot_desc") },
          { I.s("opt.level_recommended"), fmt(lv.recommended, 3), I.s("opt.level_recommended_desc") },
        })
      end
      if b.machines and #b.machines > 0 then
        add_text(c, I.s("opt.machines_title"), { bold = true, color = COLOR.head })
        add_text(c, I.s("opt.machines_hint"), { color = COLOR.dim })
        for _, m in ipairs(b.machines) do
          add_text(c, I.s("opt.machine_line", tostring(int(m.n)), tostring(m.p), string.format("%.2f", m.uv or 0), tostring(m.kinds)),
            { color = COLOR.media, indent = 18 })
        end
      elseif b.kind == "target" then
        add_text(c, I.s("opt.no_machines"), { color = COLOR.ok })
      end
      if b.rows and #b.rows > 0 then
        add_text(c, I.s("opt.rows_title"), { bold = true, color = COLOR.head })
        add_text(c, I.s("opt.rows_hint"), { color = COLOR.dim })
        local rows = {}
        for _, r in ipairs(b.rows) do
          rows[#rows + 1] = { r.process, fmt(r.cap, 1), fmt(r.now, 2), fmt(r.rec, 2), string.format("%+.2f", r.delta or 0),
            (r.add or 0) > 0 and ("+" .. fmt(r.add, 2)) or "", I.d(r.why) }
        end
        add_grid(c, { I.s("opt.col_process"), I.s("opt.col_cap"), I.s("opt.col_now"), I.s("opt.col_rec"), I.s("opt.col_delta"), I.s("opt.col_add"), I.s("opt.col_why") }, rows)
      end
      if b.binding and #b.binding > 0 then
        add_text(c, I.s("opt.binding_title"), { bold = true, color = COLOR.head })
        add_text(c, I.s("opt.binding_hint"), { color = COLOR.dim })
        for _, x in ipairs(b.binding) do
          local kind = I.s((x.type == "item") and "opt.binding_resource" or "opt.binding_capacity")
          add_text(c, I.s("opt.binding_line", kind, tostring(x.name), string.format("%.4f", x.v or 0)), { color = COLOR.info, indent = 18 })
        end
      end
      add_text(c, I.s("opt.zero_note"), { color = COLOR.dim })
    end
  end
end

-- ---------------------------------------------------------------- AVANZADO
local function payload_status_text()
  local p = storage.payload
  if not p then return I.s("adv.status_none") end
  return I.s("adv.status", tostring(int(p.tick)), age_text(p.tick), source_text(p),
    tostring(#((p.diag or {}).findings or {})), tostring(#(p.opt or {})))
end

local function build_data(c)
  add_text(c, I.s("adv.title"), { large = true, color = COLOR.head })
  add_text(c, I.s("adv.intro"))
  add_text(c, I.s("adv.step1"))
  add_text(c, I.s("adv.step2"))
  add_text(c, I.s("adv.step3"))
  add_text(c, I.s("adv.tick_hint"), { color = COLOR.dim })

  c.add{ type = "line" }
  add_text(c, I.s("adv.python_title"), { bold = true, color = COLOR.head })
  add_text(c, I.s("adv.python_hint"), { color = COLOR.dim })
  add_text(c, "  " .. PY_HINT, { color = COLOR.info })
  add_text(c, I.s("adv.python_paste"), { color = COLOR.dim })
  local box = c.add{ type = "text-box", name = "factorysvd_paste", text = "" }
  box.word_wrap = true
  box.style.width = 700
  box.style.height = 90
  local row = c.add{ type = "flow", direction = "horizontal" }
  row.style.horizontal_spacing = 8
  row.add{ type = "button", name = "factorysvd_apply", caption = I.s("adv.apply") }
  row.add{ type = "button", name = "factorysvd_clear", caption = I.s("adv.clear") }
  local st = c.add{ type = "label", name = "factorysvd_payload_status", caption = payload_status_text() }
  st.style.single_line = false
  st.style.maximal_width = 700
end

-- ---------------------------------------------------------------- ventana
local TABS = {
  { id = "resumen", caption = I.s("tab.summary"), tooltip = I.s("tab.summary_tip") },
  { id = "diag", caption = I.s("tab.diag"), tooltip = I.s("tab.diag_tip") },
  { id = "svd", caption = I.s("tab.svd"), tooltip = I.s("tab.svd_tip") },
  { id = "opt", caption = I.s("tab.opt"), tooltip = I.s("tab.opt_tip") },
  { id = "datos", caption = I.s("tab.advanced"), tooltip = I.s("tab.advanced_tip") },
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
  local title = bar.add{ type = "label", caption = I.s("gui.title"), style = "frame_title" }
  title.ignored_by_interaction = true
  local filler = bar.add{ type = "empty-widget", style = "draggable_space_header" }
  filler.style.horizontally_stretchable = true
  filler.style.height = 24
  filler.ignored_by_interaction = true
  bar.add{ type = "sprite-button", name = "factorysvd_close", style = "frame_action_button",
    sprite = "utility/close", hovered_sprite = "utility/close_black", clicked_sprite = "utility/close_black" }

  local head = frame.add{ type = "flow", name = "factorysvd_header", direction = "horizontal" }
  head.style.vertical_align = "center"
  head.style.horizontal_spacing = 10
  local hs = head.add{ type = "label", name = "factorysvd_header_status", caption = "" }
  hs.style.font = "default-bold"
  hs.style.font_color = COLOR.dim
  local spacer = head.add{ type = "empty-widget" }
  spacer.style.horizontally_stretchable = true
  local hint = head.add{ type = "label", caption = I.s("gui.computed_in_game") }
  hint.style.font_color = COLOR.dim

  local guide = frame.add{ type = "label", caption = I.s("gui.guide") }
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
  local refresh = bottom.add{ type = "button", name = "factorysvd_refresh", caption = I.s("gui.refresh") }
  refresh.tooltip = I.s("gui.refresh_tip")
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
      tooltip = I.s("gui.toggle_tip") }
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
    M.set_status(player, I.s("adv.empty_box"))
    return
  end
  local ok, data = pcall(helpers.json_to_table, raw)
  if not ok or type(data) ~= "table" then
    M.set_status(player, I.s("adv.invalid_json"))
    return
  end
  if data.v ~= 1 or type(data.svd) ~= "table" or type(data.summary) ~= "table" or type(data.diag) ~= "table" then
    M.set_status(player, I.s("adv.not_v1"))
    return
  end
  data.source = data.source or "python"
  storage.payload = data
  datos.factorysvd_paste.text = ""
  M.refresh(player)
  M.set_status(player, I.s("adv.loaded"))
end

function M.clear_payload(player)
  storage.payload = nil
  M.refresh(player)
  M.set_status(player, I.s("adv.cleared"))
end

return M
