-- FactorySVD · diagnose.lua
-- MÓDULO A — Diagnóstico: cuellos de botella con causa raíz, recursos insuficientes, máquinas infrautilizadas,
-- desequilibrios, capacidad y logística de cofres. Puerto fiel de diagnose.py (mismos umbrales y mismas reglas).
-- El SVD describe la estructura; los cuellos de botella salen de estados de máquina, ingredientes faltantes,
-- estadísticas e inventarios. Lua puro; los textos van en ASCII/Latin-1 para la fuente de Factorio.

local Model = require("model")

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
      diag.notes[#diag.notes + 1] = "El export no trae 'ingredientes faltantes' (mod anterior a v0.2): no se puede atribuir la parada de las maquinas a un ingrediente concreto; se omite el analisis de causa raiz."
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
      local ev = { string.format("%s u.v. de maquinas sin '%s' (%.0f%% de la capacidad que lo consume)", fmt(starved), name, frac * 100) }
      local stock = inv and inv_total(inv, name) or nil
      if #prod == 0 then
        if stock ~= nil and stock >= STOCK_USEFUL then
          ev[#ev + 1] = string.format("hay %s unidades en cofres, pero las maquinas no las reciben", fmt(stock))
          add(diag, "logistica", frac >= 0.5 and "alta" or "media", name,
            string.format("Hay stock de '%s' pero las maquinas consumidoras se quedan sin el: problema de distribucion (cintas/robots/inserters), no de produccion.", name), ev)
          setv(name, "logistica")
        else
          if obs and obs[name] then
            ev[#ev + 1] = string.format("suministro observado %.2f ud/s frente a consumo %.2f ud/s", obs[name][1], obs[name][2])
          end
          if stock ~= nil then ev[#ev + 1] = "stock en cofres: " .. fmt(stock) end
          add(diag, "recurso_insuficiente", frac >= 0.5 and "alta" or "media", name,
            string.format("'%s' es una entrada externa y no llega en cantidad suficiente (mineria/importacion/logistica de entrada).", name), ev)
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
        ev[#ev + 1] = string.format("productores: %.0f%% trabajando, %.0f%% sin ingredientes, %.0f%% con salida llena, %.0f%% sin energia/combustible",
          work * 100, starv_p * 100, blocked * 100, energy * 100)
        local kind
        if energy >= 0.2 then
          kind = "energia"
          add(diag, "cuello_de_botella", "alta", name,
            string.format("Los productores de '%s' estan parados por energia/combustible mientras otras maquinas lo necesitan.", name), ev)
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
            parts[#parts + 1] = string.format("%s (%s u.v.)", t[1], fmt(t[2]))
            names[#names + 1] = t[1]
          end
          ev[#ev + 1] = "a los productores les falta: " .. table.concat(parts, ", ")
          info[name] = { upstream = names, starved = starved }
        elseif blocked >= BLOCKED_TH then
          kind = "transporte"
          add(diag, "logistica", "alta", name,
            string.format("Los productores de '%s' tienen la salida llena mientras sus consumidores no lo reciben: problema de transporte (cintas/inserters/prioridades).", name), ev)
        elseif work >= SATURATED then
          kind = "capacidad"
          local best = prod[1]
          for _, j in ipairs(prod) do
            if model.A[i][j] > model.A[i][best] then best = j end
          end
          local g = model.processes[best]
          local add_uv = demand / model.A[i][best]
          local add_m = ceil(add_uv / g.max_speed - 1e-9)
          ev[#ev + 1] = string.format("demanda insatisfecha ~ %.2f ud/s -> ~ %.2f u.v. mas de '%s' (~ %d maquinas de v=%g)", demand, add_uv, g.label, add_m, g.max_speed)
          ev[#ev + 1] = "estimacion de primer orden: ampliar este proceso puede exigir ampliar los de aguas arriba (usa la pestana Optimizacion)"
          add(diag, "cuello_de_botella", "alta", name,
            string.format("Cuello de botella de capacidad: los productores de '%s' estan saturados y aun asi faltan unidades.", name), ev)
          info[name] = { starved = starved, add_uv = add_uv, add_m = add_m }
        else
          kind = "parcial"
          add(diag, "cuello_de_botella", "media", name,
            string.format("La produccion de '%s' es insuficiente o intermitente: los productores no estan saturados ni bloqueados ni sin ingredientes (revisar entrada/salida de cada maquina).", name), ev)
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
      local text = table.concat(chain, " <- ") .. ((verdict[root] ~= nil) and ("   [causa raiz: " .. verdict[root] .. "]") or "")
      diag.chains[#diag.chains + 1] = text
      add(diag, "cuello_de_botella", "media", name,
        string.format("'%s' escasea como CONSECUENCIA de una escasez aguas arriba (no anadas capacidad aqui).", name),
        { table.concat(chain, " <- ") })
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
      local dom, domv = "salida llena", blocked
      if starved > domv then dom, domv = "sin ingredientes", starved end
      if energy > domv then dom, domv = "sin energia/combustible", energy end
      local sts = {}
      for st, v in pairs(g.status_capacity) do sts[#sts + 1] = { st, v } end
      table.sort(sts, function(a, b)
        if a[2] ~= b[2] then return a[2] > b[2] end
        return a[1] < b[1]
      end)
      local parts = {}
      for _, t in ipairs(sts) do parts[#parts + 1] = string.format("%s=%.0f%%", t[1], t[2] / cap * 100) end
      local ev = { string.format("ahora trabajan %.0f%% de %s u.v.; estados: %s", working * 100, fmt(cap), table.concat(parts, ", ")) }
      if u_obs ~= nil then
        ev[#ev + 1] = string.format("utilizacion estimada con estadisticas: %.0f%% (~ %s u.v.)", u_obs * 100, fmt(act.x[j]))
      elseif act ~= nil then
        ev[#ev + 1] = "utilizacion con estadisticas: no identificable (solo produce/consume fluidos, que no se exportan)"
      end
      local all_final = true
      for _, s in ipairs(g.products) do
        if kinds[Model.stack_key(s)] ~= "final" then all_final = false end
      end
      if energy >= 0.3 then
        add(diag, "infrautilizada", "alta", g.label, string.format("'%s' esta parada por energia/combustible (%.0f%% de su capacidad).", g.label, energy * 100), ev, cap)
      elseif dom == "salida llena" and blocked >= 0.3 and all_final then
        add(diag, "infrautilizada", "info", g.label,
          string.format("'%s' tiene la salida llena (%.0f%%): su producto final no se retira (normal si ya tienes suficiente; si no, revisa el cofre/cinta de salida).", g.label, blocked * 100), ev, cap)
      elseif dom == "salida llena" and blocked >= 0.3 then
        local extra = ""
        if u_obs ~= nil then
          local spare = cap - 1.3 * act.x[j]
          if spare >= g.max_speed then
            extra = string.format(" Capacidad sobrante estimada ~ %d maquina(s) de v=%g (con 30%% de margen).", math.floor(spare / g.max_speed), g.max_speed)
          end
        end
        add(diag, "infrautilizada", "media", g.label,
          string.format("'%s' esta bloqueada por salida llena (%.0f%%): produce mas de lo que se consume.%s", g.label, blocked * 100, extra), ev, cap)
      elseif dom == "sin ingredientes" and starved >= 0.3 then
        local miss = top_missing(g.missing_capacity, nil, 3)
        if #miss > 0 then
          local mp = {}
          for _, t in ipairs(miss) do mp[#mp + 1] = string.format("%s (%s u.v.)", t[1], fmt(t[2])) end
          ev[#ev + 1] = "les falta: " .. table.concat(mp, ", ")
        end
        add(diag, "infrautilizada", "info", g.label,
          string.format("'%s' esta parada por falta de ingredientes (%.0f%%): es consecuencia, no un exceso de capacidad.", g.label, starved * 100), ev, cap)
      else
        add(diag, "infrautilizada", "info", g.label,
          string.format("'%s' trabaja poco (%.0f%%) sin una causa dominante en los estados.", g.label, working * 100), ev, cap)
      end
    end
  end
end

-- ------------------------------------------------------------------ desequilibrios y capacidad (estadísticas)
local function balance(model, exp, diag, obs)
  if obs == nil then
    diag.notes[#diag.notes + 1] = "Sin dos snapshots de estadisticas (o con contadores reiniciados): no hay analisis de desequilibrios ni de saturacion observada."
    return
  end
  local win = (exp.stats.tick - exp.stats_prev.tick) / 60.0
  if win < SHORT_WINDOW_S then
    diag.notes[#diag.notes + 1] = string.format("Ventana de observacion corta (%.1f s; resolucion ~ %.3f ud/s): las tasas de items lentos son poco fiables.", win, 1 / win)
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
          string.format("Los productores de '%s' funcionan al %.0f%% de su maximo: casi sin margen para crecer.", name, p / pos[i] * 100),
          { string.format("produccion observada %.2f de %.2f ud/s max.", p, pos[i]) })
      end
      if not (kinds[name] == "final" and c == 0) and flow >= IMB_ABS and abs(p - c) / flow >= IMB_REL then
        local ev = { string.format("producido %.3f ud/s, consumido %.3f ud/s (neto %+.3f)", p, c, p - c) }
        if c > p then
          if inv then
            local stock = inv_total(inv, name)
            if stock > 0 then
              ev[#ev + 1] = string.format("stock en cofres %s -> se agotaria en ~ %.0f min a este ritmo", fmt(stock), stock / (c - p) / 60)
            else
              ev[#ev + 1] = "stock en cofres " .. fmt(stock) .. " (vacio)"
            end
          end
          add(diag, "desequilibrio", "media", name,
            string.format("Se consume mas '%s' del que se produce (deficit %.2f ud/s): se esta gastando stock, o lo consume algo fuera del modelo (crafteo manual, combustible).", name, c - p), ev)
        else
          if inv and invp and inv.tick > invp.tick then
            local dstock = (inv_total(inv, name) - inv_total(invp, name)) / ((inv.tick - invp.tick) / 60.0)
            ev[#ev + 1] = string.format("variacion de stock en cofres %+.3f ud/s entre exports", dstock)
          end
          add(diag, "desequilibrio", "info", name,
            string.format("Se produce mas '%s' del que se consume (superavit %.2f ud/s): se acumula o hay maquinas bloqueadas.", name, p - c), ev)
        end
      end
    end
  end
end

-- ------------------------------------------------------------------ logística de cofres
local function chests(exp, diag)
  local inv = exp.inventories
  if not inv then
    diag.notes[#diag.notes + 1] = "El export no incluye inventarios de cofres (mod anterior a v0.2): se omite el analisis de stock y logistica."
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
      local ev = { string.format("pedido %s, en solicitantes %s, faltan %s; stock en proveedores/almacen %s", fmt(q), fmt(held[it] or 0), fmt(unmet), fmt(supply)) }
      local sev = (unmet / q >= 0.5) and "alta" or "media"
      if supply >= unmet then
        add(diag, "logistica", sev, it,
          string.format("Los cofres solicitantes no estan cubiertos aunque hay stock de '%s' en la red: cuello logistico (robots insuficientes, cobertura o prioridades).", it), ev)
      else
        add(diag, "recurso_insuficiente", sev, it,
          string.format("Los pedidos de '%s' no se pueden cubrir: no hay stock suficiente en proveedores/almacen (falta produccion).", it), ev)
      end
    end
  end
  for _, gname in ipairs(gnames) do
    local g = inv.groups[gname]
    if g.slots > 0 and g.empty_slots / g.slots < FULL_CHEST then
      add(diag, "logistica", "media", gname,
        string.format("Los cofres '%s' estan casi llenos (%d/%d huecos libres): riesgo de bloquear la produccion que los alimenta.", gname, g.empty_slots, g.slots),
        { string.format("%d cofres", g.count) })
    end
  end
end

-- ------------------------------------------------------------------ eficiencia en el tiempo
-- series = lista de { tick, efficiency, rel_residual } (una por ventana valida del historial)
local function efficiency(diag, series)
  if #series == 0 then
    diag.notes[#diag.notes + 1] = "No hay ventanas de >= 60 s en el historial: no se puede estudiar la evolucion de la eficiencia (mod v0.2 y partida abierta unos minutos)."
    return nil
  end
  local ev = {}
  for k = max(1, #series - 5), #series do
    local s = series[k]
    ev[#ev + 1] = string.format("t=%.1f min: ef=%.1f%% (ajuste: residuo relativo %.2f)", s.tick / 3600, s.efficiency * 100, s.rel_residual)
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
      ev[#ev + 1] = string.format("tendencia (ajuste lineal sobre %.0f min de juego): %+.2f puntos porcentuales por minuto", span, per_min * 100)
    else
      ev[#ev + 1] = string.format("tendencia (ajuste lineal sobre %.0f min de juego): %+.1f puntos porcentuales por hora", span, slope * 100)
    end
  elseif #series == 2 then
    ev[#ev + 1] = string.format("variacion entre ventanas: %+.1f puntos porcentuales", 100 * (series[2].efficiency - series[1].efficiency))
  end
  add(diag, "eficiencia", "info", "global",
    string.format("Eficiencia = fraccion de la capacidad instalada realmente usada: %.1f%% en la ultima ventana.", series[#series].efficiency * 100), ev)
  return slope
end

--- Diagnóstico completo. act = actividad de la última ventana (o nil); series = eficiencia por ventana.
function D.diagnose(model, exp, obs, act, series)
  local diag = { findings = {}, notes = {}, root_causes = {}, root_order = {}, chains = {} }
  if act ~= nil and act.rel_residual > 0.5 then
    diag.notes[#diag.notes + 1] = string.format("El modelo explica mal las tasas observadas (residuo relativo %.2f): la utilizacion estimada es poco fiable.", act.rel_residual)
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
    if a.t ~= b.t then return a.t < b.t end
    return a.seq < b.seq
  end)
  return diag
end

return D
