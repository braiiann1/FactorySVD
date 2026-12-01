-- FactorySVD · diagnose.lua
-- MÓDULO A — Diagnóstico: cuellos de botella con causa raíz, recursos insuficientes, máquinas infrautilizadas,
-- desequilibrios, capacidad y logística de cofres. Puerto fiel de diagnose.py (mismos umbrales y mismas reglas).
-- El SVD describe la estructura; los cuellos de botella salen de estados de máquina, ingredientes faltantes,
-- estadísticas e inventarios. Lua puro; los textos son LocalisedStrings (es/en) que la GUI resuelve por jugador.

local Model = require("model")
local I = require("i18n")

local D = {}
local abs, max, min, ceil = math.abs, math.max, math.min, math.ceil

local STARVE_FRAC, SATURATED, BLOCKED_TH, STARVED_PROD = 0.15, 0.70, 0.30, 0.50
local UNDERUSED, NEAR_SAT, IMB_REL, IMB_ABS = 0.30, 0.85, 0.20, 0.05
local STOCK_USEFUL, FULL_CHEST, SHORT_WINDOW_S = 50, 0.05, 60.0
local SEV_ORDER = { alta = 1, media = 2, info = 3 }
D.THRESHOLDS = { STARVE_FRAC = STARVE_FRAC, SATURATED = SATURATED, BLOCKED = BLOCKED_TH, STARVED_PROD = STARVED_PROD,
                 UNDERUSED = UNDERUSED, NEAR_SAT = NEAR_SAT }

local function fmt(x)
  local s = string.format("%.1f", x)
  local sign, int, dec = s:match("^(-?)(%d+)(%.%d+)$")
  int = int:reverse():gsub("(%d%d%d)", "%1 "):reverse():gsub("^ ", "")
  return sign .. int .. dec
end

local function sum_states(g, set)
  local s = 0
  for st, v in pairs(g.status_capacity) do
    if set[st] then s = s + v end
  end
  return s
end

local function inv_total(inv, item, filter)
  local s = 0
  if not inv then return 0 end
  for name, g in pairs(inv.groups or {}) do
    if (not filter) or filter(name) then s = s + ((g.contents or {})[item] or 0) end
  end
  return s
end

local function is_provider(name)
  return name:find("passive-provider", 1, true) or name:find("active-provider", 1, true) or name:find("storage", 1, true)
end

local function top_missing(map, exclude, n)
  local arr = {}
  for k, v in pairs(map or {}) do
    if k ~= exclude then arr[#arr + 1] = { k, v } end
  end
  table.sort(arr, function(a, b)
    if a[2] ~= b[2] then return a[2] > b[2] end
    return a[1] < b[1]
  end)
  while #arr > n do arr[#arr] = nil end
  return arr
end

local function add(diag, c, s, t, x, e, w)
  diag.findings[#diag.findings + 1] = { c = c, s = s, t = t, x = x, e = e or {}, w = w or 0, seq = #diag.findings + 1 }
end

-- ------------------------------------------------------------------ escasez y causas raíz
local function scarcity(model, exp, diag, obs)
  local inv = exp.inventories
  for _, g in ipairs(model.processes) do
    if g.missing_capacity == nil then
      diag.notes[#diag.notes + 1] = I.s("diag.note_no_missing")
      return
    end
  end
  local verdict, info, vorder = {}, {}, {}
  local function setv(name, kind)
    if verdict[name] == nil then vorder[#vorder + 1] = name end
    verdict[name] = kind
  end
  for i, name in ipairs(model.items) do
    local cons, prod, cons_cap, starved, demand = {}, {}, 0, 0, 0
    for j = 1, model.n do
      local a = model.A[i][j]
      if a < 0 then
        cons[#cons + 1] = j
        cons_cap = cons_cap + model.processes[j].capacity
        local miss = model.processes[j].missing_capacity[name] or 0
        starved = starved + miss
        demand = demand + miss * (-a)
      elseif a > 0 then
        prod[#prod + 1] = j
      end
    end
    local frac = (cons_cap > 0) and (starved / cons_cap) or 0
    if #cons > 0 and starved > 0 and frac >= STARVE_FRAC then
      local ev = { I.s("diag.ev_starved", fmt(starved), name, string.format("%.0f", frac * 100)) }
      local stock = inv and inv_total(inv, name) or nil
      if #prod == 0 then
        if stock ~= nil and stock >= STOCK_USEFUL then
          ev[#ev + 1] = I.s("diag.ev_stock_not_received", fmt(stock))
          add(diag, "logistica", frac >= 0.5 and "alta" or "media", name,
            I.s("diag.f_stock_logistics", name), ev)
          setv(name, "logistica")
        else
          if obs and obs[name] then
            ev[#ev + 1] = I.s("diag.ev_supply_demand", string.format("%.2f", obs[name][1]), string.format("%.2f", obs[name][2]))
          end
          if stock ~= nil then ev[#ev + 1] = I.s("diag.ev_stock", fmt(stock)) end
          add(diag, "recurso_insuficiente", frac >= 0.5 and "alta" or "media", name,
            I.s("diag.f_external", name), ev)
          setv(name, "externo")
        end
        info[name] = { starved = starved }
      else
        local pc, work, blocked, starv_p, energy = 0, 0, 0, 0, 0
        for _, j in ipairs(prod) do
          local g = model.processes[j]
          pc = pc + g.capacity
          work = work + (g.status_capacity.working or 0)
          blocked = blocked + sum_states(g, Model.BLOCKED)
          starv_p = starv_p + sum_states(g, Model.SHORTAGE)
          energy = energy + sum_states(g, Model.ENERGY)
        end
        work, blocked, starv_p, energy = work / pc, blocked / pc, starv_p / pc, energy / pc
        ev[#ev + 1] = I.s("diag.ev_producers", string.format("%.0f", work * 100), string.format("%.0f", starv_p * 100),
          string.format("%.0f", blocked * 100), string.format("%.0f", energy * 100))
        local kind
        if energy >= 0.2 then
          kind = "energia"
          add(diag, "cuello_de_botella", "alta", name,
            I.s("diag.f_energy", name), ev)
        elseif starv_p >= STARVED_PROD then
          kind = "consecuencia"
          local ups = {}
          for _, j in ipairs(prod) do
            for k, v in pairs(model.processes[j].missing_capacity) do
              if k ~= name then ups[k] = (ups[k] or 0) + v end
            end
          end
          local top = top_missing(ups, nil, 3)
          local parts, names = {}, {}
          for _, t in ipairs(top) do
            parts[#parts + 1] = I.s("diag.upstream_part", t[1], fmt(t[2]))
            names[#names + 1] = t[1]
          end
          ev[#ev + 1] = I.s("diag.ev_upstream_missing", I.join(", ", parts))
          info[name] = { upstream = names, starved = starved }
        elseif blocked >= BLOCKED_TH then
          kind = "transporte"
          add(diag, "logistica", "alta", name,
            I.s("diag.f_transport", name), ev)
        elseif work >= SATURATED then
          kind = "capacidad"
          local best = prod[1]
          for _, j in ipairs(prod) do
            if model.A[i][j] > model.A[i][best] then best = j end
          end
          local g = model.processes[best]
          local add_uv = demand / model.A[i][best]
          local add_m = ceil(add_uv / g.max_speed - 1e-9)
          ev[#ev + 1] = I.s("diag.ev_demand", string.format("%.2f", demand), string.format("%.2f", add_uv), g.label,
            string.format("%d", add_m), string.format("%g", g.max_speed))
          ev[#ev + 1] = I.s("diag.ev_first_order")
          add(diag, "cuello_de_botella", "alta", name,
            I.s("diag.f_capacity", name), ev)
          info[name] = { starved = starved, add_uv = add_uv, add_m = add_m }
        else
          kind = "parcial"
          add(diag, "cuello_de_botella", "media", name,
            I.s("diag.f_partial", name), ev)
        end
        setv(name, kind)
        if info[name] == nil then info[name] = { starved = starved } end
      end
    end
  end
  -- cadenas de causalidad hasta una causa raíz
  for _, name in ipairs(vorder) do
    if verdict[name] == "consecuencia" then
      local chain, cur, seen = { name }, name, { [name] = true }
      while verdict[cur] == "consecuencia" do
        local nxt = nil
        for _, k in ipairs(info[cur].upstream) do
          if verdict[k] ~= nil and not seen[k] then nxt = k; break end
        end
        if nxt == nil then
          nxt = info[cur].upstream[1]
          if nxt then chain[#chain + 1] = nxt end
          break
        end
        chain[#chain + 1] = nxt
        seen[nxt] = true
        cur = nxt
      end
      local root = chain[#chain]
      local chain_ls = I.join(" <- ", chain)
      local text = (verdict[root] ~= nil)
        and I.s("diag.chain", chain_ls, I.cause(verdict[root]))
        or I.s("diag.chain_no_root", chain_ls)
      diag.chains[#diag.chains + 1] = text
      add(diag, "cuello_de_botella", "media", name,
        I.s("diag.f_consequence", name),
        { chain_ls })
    end
  end
  diag.root_causes, diag.root_order = verdict, vorder
end

-- ------------------------------------------------------------------ infrautilización
local function underused(model, diag, act)
  local kinds = Model.classify_items(model)
  for j, g in ipairs(model.processes) do
    local cap = g.capacity
    local working = (g.status_capacity.working or 0) / cap
    local u_obs = (act ~= nil and act.identified[j]) and act.utilization[j] or nil
    local low_snap = working < UNDERUSED
    local low_obs = (u_obs ~= nil) and (u_obs < UNDERUSED * 0.67)
    if low_snap or low_obs then
      local blocked = sum_states(g, Model.BLOCKED) / cap
      local starved = sum_states(g, Model.SHORTAGE) / cap
      local energy = sum_states(g, Model.ENERGY) / cap
      local dom_key, domv = "blocked", blocked
      if starved > domv then dom_key, domv = "starved", starved end
      if energy > domv then dom_key, domv = "energy", energy end
      local sts = {}
      for st, v in pairs(g.status_capacity) do sts[#sts + 1] = { st, v } end
      table.sort(sts, function(a, b)
        if a[2] ~= b[2] then return a[2] > b[2] end
        return a[1] < b[1]
      end)
      local parts = {}
      for _, t in ipairs(sts) do
        parts[#parts + 1] = I.s("diag.state_pct", I.state(t[1]), string.format("%.0f", t[2] / cap * 100))
      end
      local ev = { I.s("diag.ev_underused", string.format("%.0f", working * 100), fmt(cap), I.join(", ", parts)) }
      if u_obs ~= nil then
        ev[#ev + 1] = I.s("diag.ev_util_stats", string.format("%.0f", u_obs * 100), fmt(act.x[j]))
      elseif act ~= nil then
        ev[#ev + 1] = I.s("diag.ev_util_unident")
      end
      local all_final = true
      for _, s in ipairs(g.products) do
        if kinds[Model.stack_key(s)] ~= "final" then all_final = false end
      end
      if energy >= 0.3 then
        add(diag, "infrautilizada", "alta", g.label,
          I.s("diag.f_underused_energy", g.label, string.format("%.0f", energy * 100)), ev, cap)
      elseif dom_key == "blocked" and blocked >= 0.3 and all_final then
        add(diag, "infrautilizada", "info", g.label,
          I.s("diag.f_underused_blocked_final", g.label, string.format("%.0f", blocked * 100)), ev, cap)
      elseif dom_key == "blocked" and blocked >= 0.3 then
        local extra = ""
        if u_obs ~= nil then
          local spare = cap - 1.3 * act.x[j]
          if spare >= g.max_speed then
            extra = I.s("diag.ev_spare", string.format("%d", math.floor(spare / g.max_speed)), string.format("%g", g.max_speed))
          end
        end
        add(diag, "infrautilizada", "media", g.label,
          I.s("diag.f_underused_blocked", g.label, string.format("%.0f", blocked * 100), extra), ev, cap)
      elseif dom_key == "starved" and starved >= 0.3 then
        local miss = top_missing(g.missing_capacity, nil, 3)
        if #miss > 0 then
          local mp = {}
          for _, t in ipairs(miss) do mp[#mp + 1] = I.s("diag.upstream_part", t[1], fmt(t[2])) end
          ev[#ev + 1] = I.s("diag.ev_missing", I.join(", ", mp))
        end
        add(diag, "infrautilizada", "info", g.label,
          I.s("diag.f_underused_starved", g.label, string.format("%.0f", starved * 100)), ev, cap)
      else
        add(diag, "infrautilizada", "info", g.label,
          I.s("diag.f_underused_other", g.label, string.format("%.0f", working * 100)), ev, cap)
      end
    end
  end
end

-- ------------------------------------------------------------------ desequilibrios y capacidad (estadísticas)
local function balance(model, exp, diag, obs)
  if obs == nil then
    diag.notes[#diag.notes + 1] = I.s("diag.note_no_obs")
    return
  end
  local win = (exp.stats.tick - exp.stats_prev.tick) / 60.0
  if win < SHORT_WINDOW_S then
    diag.notes[#diag.notes + 1] = I.s("diag.note_short_window", string.format("%.1f", win), string.format("%.3f", 1 / win))
  end
  local pos = Model.capacity_bounds(model)
  local kinds = Model.classify_items(model)
  local inv, invp = exp.inventories, exp.inventories_prev
  for i, name in ipairs(model.items) do
    local r = obs[name]
    if r then
      local p, c = r[1], r[2]
      local flow = max(p, c)
      if pos[i] > 0 and p / pos[i] >= NEAR_SAT and p >= IMB_ABS then
        add(diag, "capacidad", "media", name,
          I.s("diag.f_near_sat", name, string.format("%.0f", p / pos[i] * 100)),
          { I.s("diag.ev_near_sat", string.format("%.2f", p), string.format("%.2f", pos[i])) })
      end
      if not (kinds[name] == "final" and c == 0) and flow >= IMB_ABS and abs(p - c) / flow >= IMB_REL then
        local ev = { I.s("diag.ev_flow", string.format("%.3f", p), string.format("%.3f", c), string.format("%+.3f", p - c)) }
        if c > p then
          if inv then
            local stock = inv_total(inv, name)
            if stock > 0 then
              ev[#ev + 1] = I.s("diag.ev_stock_depletion", fmt(stock), string.format("%.0f", stock / (c - p) / 60))
            else
              ev[#ev + 1] = I.s("diag.ev_stock_empty", fmt(stock))
            end
          end
          add(diag, "desequilibrio", "media", name,
            I.s("diag.f_deficit", name, string.format("%.2f", c - p)), ev)
        else
          if inv and invp and inv.tick > invp.tick then
            local dstock = (inv_total(inv, name) - inv_total(invp, name)) / ((inv.tick - invp.tick) / 60.0)
            ev[#ev + 1] = I.s("diag.ev_stock_variation", string.format("%+.3f", dstock))
          end
          add(diag, "desequilibrio", "info", name,
            I.s("diag.f_surplus", name, string.format("%.2f", p - c)), ev)
        end
      end
    end
  end
end

-- ------------------------------------------------------------------ logística de cofres
local function chests(exp, diag)
  local inv = exp.inventories
  if not inv then
    diag.notes[#diag.notes + 1] = I.s("diag.note_no_inv")
    return
  end
  local requested, held, names = {}, {}, {}
  local gnames = {}
  for name in pairs(inv.groups or {}) do gnames[#gnames + 1] = name end
  table.sort(gnames)
  for _, gname in ipairs(gnames) do
    local g = inv.groups[gname]
    for it, q in pairs(g.requests or {}) do
      if requested[it] == nil then names[#names + 1] = it end
      requested[it] = (requested[it] or 0) + q
      held[it] = (held[it] or 0) + ((g.contents or {})[it] or 0)
    end
  end
  table.sort(names)
  for _, it in ipairs(names) do
    local q = requested[it]
    local unmet = q - (held[it] or 0)
    if unmet > 0 then
      local supply = inv_total(inv, it, is_provider)
      local ev = { I.s("diag.ev_requests", fmt(q), fmt(held[it] or 0), fmt(unmet), fmt(supply)) }
      local sev = (unmet / q >= 0.5) and "alta" or "media"
      if supply >= unmet then
        add(diag, "logistica", sev, it,
          I.s("diag.f_chest_logistics", it), ev)
      else
        add(diag, "recurso_insuficiente", sev, it,
          I.s("diag.f_chest_insufficient", it), ev)
      end
    end
  end
  for _, gname in ipairs(gnames) do
    local g = inv.groups[gname]
    if g.slots > 0 and g.empty_slots / g.slots < FULL_CHEST then
      add(diag, "logistica", "media", gname,
        I.s("diag.f_chest_full", gname, string.format("%d", g.empty_slots), string.format("%d", g.slots)),
        { I.s("diag.ev_chest_count", string.format("%d", g.count)) })
    end
  end
end

-- ------------------------------------------------------------------ eficiencia en el tiempo
-- series = lista de { tick, efficiency, rel_residual } (una por ventana valida del historial)
local function efficiency(diag, series)
  if #series == 0 then
    diag.notes[#diag.notes + 1] = I.s("diag.note_no_windows")
    return nil
  end
  local ev = {}
  for k = max(1, #series - 5), #series do
    local s = series[k]
    ev[#ev + 1] = I.s("diag.ev_eff_window", string.format("%.1f", s.tick / 3600),
      string.format("%.1f", s.efficiency * 100), string.format("%.2f", s.rel_residual))
  end
  local slope = nil
  if #series >= 3 then
    local n, sx, sy, sxx, sxy = #series, 0, 0, 0, 0
    for _, s in ipairs(series) do
      local x = s.tick / 3600
      sx, sy, sxx, sxy = sx + x, sy + s.efficiency, sxx + x * x, sxy + x * s.efficiency
    end
    local per_min = (n * sxy - sx * sy) / (n * sxx - sx * sx)
    local span = (series[#series].tick - series[1].tick) / 3600
    slope = per_min * 60
    if span < 120 then
      ev[#ev + 1] = I.s("diag.ev_trend_min", string.format("%.0f", span), string.format("%+.2f", per_min * 100))
    else
      ev[#ev + 1] = I.s("diag.ev_trend_hour", string.format("%.0f", span), string.format("%+.1f", slope * 100))
    end
  elseif #series == 2 then
    ev[#ev + 1] = I.s("diag.ev_eff_variation", string.format("%+.1f", 100 * (series[2].efficiency - series[1].efficiency)))
  end
  add(diag, "eficiencia", "info", I.s("diag.global"),
    I.s("diag.f_efficiency", string.format("%.1f", series[#series].efficiency * 100)), ev)
  return slope
end

--- Diagnóstico completo. act = actividad de la última ventana (o nil); series = eficiencia por ventana.
function D.diagnose(model, exp, obs, act, series)
  local diag = { findings = {}, notes = {}, root_causes = {}, root_order = {}, chains = {} }
  if act ~= nil and act.rel_residual > 0.5 then
    diag.notes[#diag.notes + 1] = I.s("diag.note_bad_fit", string.format("%.2f", act.rel_residual))
  end
  scarcity(model, exp, diag, obs)
  underused(model, diag, act)
  balance(model, exp, diag, obs)
  chests(exp, diag)
  efficiency(diag, series or {})
  table.sort(diag.findings, function(a, b)
    if a.s ~= b.s then return SEV_ORDER[a.s] < SEV_ORDER[b.s] end
    if a.c ~= b.c then return a.c < b.c end
    if a.w ~= b.w then return a.w > b.w end
    return a.seq < b.seq
  end)
  return diag
end

return D
