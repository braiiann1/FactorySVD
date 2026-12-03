-- FactorySVD · numeric.lua
-- Núcleo numérico en Lua puro (sin API de Factorio): SVD de Jacobi unilateral, símplex denso en dos fases y
-- mínimos cuadrados acotados. Todo es INCREMENTAL (new / step(estado, unidades) / resultado) para repartir el
-- cálculo en ticks sin bloquear el juego, y el estado son tablas planas (se pueden guardar en `storage`).
-- Compatible con Lua 5.2 (el de Factorio): sin //, operadores de bits ni utf8.

local N = {}
local abs, sqrt, huge, max = math.abs, math.sqrt, math.huge, math.max
local EPS = 2.220446049250313e-16

-- =====================================================================================================
-- SVD de Jacobi unilateral (Hestenes): ortogonaliza las columnas de A (m x n) con rotaciones; A V = W,
-- sigma_j = |W_j|, U_j = W_j / sigma_j. Alta precisión relativa; sirve para cualquier forma (m < n, m > n).
-- Las columnas de V con sigma ~ 0 son una base ortonormal del núcleo de A.
-- =====================================================================================================
function N.svd_new(A, m, n)
  local W, V, f2 = {}, {}, 0
  for j = 1, n do
    local col, vc = {}, {}
    for i = 1, m do
      local v = A[i][j]
      col[i] = v
      f2 = f2 + v * v
    end
    for i = 1, n do vc[i] = 0 end
    vc[j] = 1
    W[j], V[j] = col, vc
  end
  return { m = m, n = n, W = W, V = V, f2 = f2, sweep = 1, p = 1, q = 2, rotated = false,
           done = (n < 2), converged = (n < 2), maxsweeps = 80, kind = "svd" }
end

--- Hasta `units` rotaciones. Devuelve true si ha terminado.
function N.svd_step(st, units)
  local m, n, W, V = st.m, st.n, st.W, st.V
  local thr = st.f2 * 1e-30
  local count = 0
  while (not st.done) and count < units do
    local p, q = st.p, st.q
    local wp, wq = W[p], W[q]
    local alpha, beta, gamma = 0, 0, 0
    for i = 1, m do
      local a, b = wp[i], wq[i]
      alpha = alpha + a * a
      beta = beta + b * b
      gamma = gamma + a * b
    end
    local prod = sqrt(alpha * beta)
    if prod > thr and abs(gamma) > 1e-15 * prod then
      local zeta = (beta - alpha) / (2 * gamma)
      local t
      if zeta >= 0 then t = 1 / (zeta + sqrt(1 + zeta * zeta)) else t = -1 / (-zeta + sqrt(1 + zeta * zeta)) end
      local c = 1 / sqrt(1 + t * t)
      local s = c * t
      for i = 1, m do
        local a, b = wp[i], wq[i]
        wp[i] = c * a - s * b
        wq[i] = s * a + c * b
      end
      local vp, vq = V[p], V[q]
      for i = 1, n do
        local a, b = vp[i], vq[i]
        vp[i] = c * a - s * b
        vq[i] = s * a + c * b
      end
      st.rotated = true
    end
    q = q + 1
    if q > n then
      p = p + 1
      q = p + 1
    end
    if p >= n then                                   -- fin de barrido
      if not st.rotated then
        st.done, st.converged = true, true
      elseif st.sweep >= st.maxsweeps then
        st.done, st.converged = true, false
      else
        st.sweep = st.sweep + 1
        st.rotated = false
        p, q = 1, 2
      end
    end
    st.p, st.q = p, q
    count = count + 1
  end
  return st.done
end

--- Resultado ordenado: S (min(m,n) valores, descendente), U (columnas con sigma > tol), V (n columnas), rango.
--- tol = rtol * sigma_1, con rtol por defecto max(m,n)*eps (el mismo criterio que numpy.linalg.matrix_rank).
function N.svd_result(st, rtol)
  local m, n = st.m, st.n
  local sig = {}
  for j = 1, n do
    local s = 0
    local col = st.W[j]
    for i = 1, m do s = s + col[i] * col[i] end
    sig[j] = sqrt(s)
  end
  local order = {}
  for j = 1, n do order[j] = j end
  table.sort(order, function(a, b)
    if sig[a] ~= sig[b] then return sig[a] > sig[b] end
    return a < b
  end)
  local smax = sig[order[1]] or 0
  local tol = (rtol or (max(m, n) * EPS)) * smax
  local S, U, V, rank = {}, {}, {}, 0
  for k = 1, n do
    local j = order[k]
    if k <= math.min(m, n) then S[k] = sig[j] end
    V[k] = st.V[j]
    if sig[j] > tol and sig[j] > 0 then
      rank = rank + 1
      local u = {}
      for i = 1, m do u[i] = st.W[j][i] / sig[j] end
      U[k] = u
    end
  end
  local cond_eff = (rank > 0) and (S[1] / S[rank]) or huge
  local cond2 = (rank < math.min(m, n)) and huge or (S[1] / S[math.min(m, n)])
  return { S = S, U = U, V = V, rank = rank, tol = tol, m = m, n = n, converged = st.converged,
           cond_effective = cond_eff, cond_2 = cond2, sweeps = st.sweep }
end

--- Conveniencia: SVD completo de una vez (tests y matrices pequeñas).
function N.svd(A, m, n, rtol)
  local st = N.svd_new(A, m, n)
  N.svd_step(st, huge)
  return N.svd_result(st, rtol)
end

--- Fracción acumulada de energía (sum sigma^2) de las k primeras componentes.
function N.energy_fraction(S)
  local total = 0
  for _, s in ipairs(S) do total = total + s * s end
  local out, acc = {}, 0
  for k, s in ipairs(S) do
    acc = acc + s * s
    out[k] = total > 0 and acc / total or 0
  end
  return out
end

-- =====================================================================================================
-- Símplex denso en dos fases:   minimizar c·z   sujeto a   A z <= b,  z >= 0      (b de cualquier signo)
-- Regla de Dantzig con retroceso a Bland si hay estancamiento (degeneración): termina siempre.
-- Escala cada fila por su coeficiente máximo (mejor condicionamiento) y devuelve duales en las unidades originales.
-- =====================================================================================================
local TOL_D, TOL_PIV = 1e-9, 1e-9

function N.lp_new(c, A, b)
  local m, nz = #A, #c
  local rs, flipped, na = {}, {}, 0
  for i = 1, m do
    local mx = 0
    for j = 1, nz do
      local v = abs(A[i][j])
      if v > mx then mx = v end
    end
    if mx < 1e-12 then mx = 1 end
    rs[i] = mx
    if b[i] / mx < 0 then flipped[i] = true; na = na + 1 end
  end
  local ncol = nz + m + na
  local T, basis, initcol = {}, {}, {}
  local art = nz + m
  for i = 1, m do
    local row = {}
    for j = 1, ncol + 1 do row[j] = 0 end
    local sgn = flipped[i] and -1 or 1
    for j = 1, nz do row[j] = sgn * A[i][j] / rs[i] end
    row[nz + i] = sgn
    row[ncol + 1] = sgn * b[i] / rs[i]
    if flipped[i] then
      art = art + 1
      row[art] = 1
      basis[i], initcol[i] = art, art
    else
      basis[i], initcol[i] = nz + i, nz + i
    end
    T[i] = row
  end
  -- fila objetivo: costes reducidos d_j y, en la última posición, -(valor del objetivo)
  local obj = {}
  for j = 1, ncol + 1 do obj[j] = 0 end
  local st = { T = T, obj = obj, m = m, nz = nz, ncol = ncol, na = na, basis = basis, initcol = initcol,
               flipped = flipped, rs = rs, c = c, b = b, A = A, phase = 1, iters = 0, stall = 0,
               status = "running", kind = "lp", maxiter = 20000 }
  if na > 0 then
    for j = nz + m + 1, ncol do obj[j] = 1 end
    for i = 1, m do
      if flipped[i] then
        local row = T[i]
        for j = 1, ncol + 1 do obj[j] = obj[j] - row[j] end
      end
    end
  else
    N.lp_phase2(st)
  end
  return st
end

function N.lp_phase2(st)
  local T, m, nz, ncol, obj = st.T, st.m, st.nz, st.ncol, st.obj
  for j = 1, ncol + 1 do obj[j] = 0 end
  for j = 1, nz do obj[j] = st.c[j] end
  for i = 1, m do
    local bj = st.basis[i]
    local cb = (bj <= nz) and st.c[bj] or 0
    if cb ~= 0 then
      local row = T[i]
      for j = 1, ncol + 1 do obj[j] = obj[j] - cb * row[j] end
    end
  end
  st.phase = 2
  st.stall = 0
end

local function pivot(st, r, e)
  local T, obj, m, w = st.T, st.obj, st.m, st.ncol + 1
  local prow = T[r]
  local pv = prow[e]
  for j = 1, w do prow[j] = prow[j] / pv end
  prow[e] = 1
  for i = 1, m do
    if i ~= r then
      local row = T[i]
      local f = row[e]
      if f ~= 0 then
        for j = 1, w do row[j] = row[j] - f * prow[j] end
        row[e] = 0
      end
    end
  end
  local f = obj[e]
  if f ~= 0 then
    for j = 1, w do obj[j] = obj[j] - f * prow[j] end
    obj[e] = 0
  end
  st.basis[r] = e
end

local function entering(st)
  local d, limit = st.obj, st.nz + st.m
  if st.stall > 30 then                              -- Bland: índice más bajo
    for j = 1, limit do
      if d[j] < -TOL_D then return j end
    end
    return nil
  end
  local best, bj = -TOL_D, nil                       -- Dantzig: el más negativo
  for j = 1, limit do
    if d[j] < best then best, bj = d[j], j end
  end
  return bj
end

local function leaving(st, e)
  local T, m, w = st.T, st.m, st.ncol + 1
  local br, bratio, bbasis = nil, huge, huge
  for i = 1, m do
    local a = T[i][e]
    if a > TOL_PIV then
      local rhs = T[i][w]
      if rhs < 0 then rhs = 0 end
      local ratio = rhs / a
      if ratio < bratio - 1e-12 or (ratio <= bratio + 1e-12 and st.basis[i] < bbasis) then
        br, bratio, bbasis = i, ratio, st.basis[i]
      end
    end
  end
  return br, bratio
end

local function finish_phase1(st)
  local w = st.ncol + 1
  local infeas = -st.obj[w]
  if infeas > 1e-7 then
    st.status = "infeasible"
    return
  end
  local limit = st.nz + st.m
  for i = 1, st.m do                                  -- sacar artificiales degeneradas de la base
    if st.basis[i] > limit then
      local row = st.T[i]
      for j = 1, limit do
        if abs(row[j]) > 1e-8 then
          local isbasic = false
          for k = 1, st.m do
            if st.basis[k] == j then isbasic = true; break end
          end
          if not isbasic then pivot(st, i, j); break end
        end
      end
    end
  end
  N.lp_phase2(st)
end

--- Hasta `units` pivotes. Devuelve el estado: running | optimal | infeasible | unbounded | iterlimit.
function N.lp_step(st, units)
  local count = 0
  while st.status == "running" and count < units do
    local e = entering(st)
    if not e then
      if st.phase == 1 then finish_phase1(st) else st.status = "optimal" end
    else
      local r, ratio = leaving(st, e)
      if not r then
        st.status = (st.phase == 2) and "unbounded" or "infeasible"
      else
        pivot(st, r, e)
        st.iters = st.iters + 1
        if ratio < 1e-12 then st.stall = st.stall + 1 else st.stall = 0 end
        if st.iters >= st.maxiter then st.status = "iterlimit" end
      end
    end
    count = count + 1
  end
  return st.status
end

--- Solución: z, objetivo y duales (d objetivo / d b_i, <= 0 para minimizar con restricciones <=).
function N.lp_result(st)
  if st.status ~= "optimal" then return { status = st.status, iters = st.iters } end
  local z = {}
  for j = 1, st.nz do z[j] = 0 end
  local w = st.ncol + 1
  for i = 1, st.m do
    local bj = st.basis[i]
    if bj <= st.nz then
      local v = st.T[i][w]
      z[bj] = (v > 0) and v or 0
    end
  end
  local objv = 0
  for j = 1, st.nz do objv = objv + st.c[j] * z[j] end
  local duals = {}
  for i = 1, st.m do
    local y = 0
    local ic = st.initcol[i]
    for k = 1, st.m do
      local bj = st.basis[k]
      if bj <= st.nz then
        local cb = st.c[bj]
        if cb ~= 0 then y = y + cb * st.T[k][ic] end
      end
    end
    local sgn = st.flipped[i] and -1 or 1
    duals[i] = y * sgn / st.rs[i]
  end
  return { status = "optimal", z = z, objective = objv, duals = duals, iters = st.iters }
end

function N.lp_solve(c, A, b)
  local st = N.lp_new(c, A, b)
  N.lp_step(st, huge)
  return N.lp_result(st)
end

-- =====================================================================================================
-- Mínimos cuadrados acotados:  min || W (M x - y) ||^2   s.t.  0 <= x <= ub
-- Descenso por coordenadas proyectado sobre las ecuaciones normales (problema convexo: converge).
-- Las columnas sin ningún coeficiente no son identificables: quedan a 0 y se marcan.
-- =====================================================================================================
function N.bvls_new(M, y, w, ub)
  local rows, n = #M, #ub
  local G, g = {}, {}
  for i = 1, n do
    local gi = {}
    for j = 1, n do gi[j] = 0 end
    G[i], g[i] = gi, 0
  end
  local ident = {}
  for j = 1, n do ident[j] = false end
  for r = 1, rows do
    local row, wr = M[r], w[r] * w[r]
    for i = 1, n do
      local a = row[i]
      if a ~= 0 then
        ident[i] = true
        local ga = G[i]
        local wa = wr * a
        for j = 1, n do
          local bj = row[j]
          if bj ~= 0 then ga[j] = ga[j] + wa * bj end
        end
        g[i] = g[i] + wa * y[r]
      end
    end
  end
  local x = {}
  for j = 1, n do x[j] = 0 end
  return { G = G, g = g, x = x, ub = ub, n = n, ident = ident, sweep = 0, maxsweeps = 6000, done = false,
           tol = 1e-11, kind = "bvls", M = M, y = y, w = w }
end

--- Hasta `units` barridos completos.
function N.bvls_step(st, units)
  local G, g, x, ub, n = st.G, st.g, st.x, st.ub, st.n
  local count = 0
  while (not st.done) and count < units do
    local maxd = 0
    for j = 1, n do
      local gjj = G[j][j]
      if st.ident[j] and gjj > 0 then
        local gr = G[j]
        local s = 0
        for k = 1, n do s = s + gr[k] * x[k] end
        local nx = x[j] - (s - g[j]) / gjj
        if nx < 0 then nx = 0 elseif nx > ub[j] then nx = ub[j] end
        local d = abs(nx - x[j])
        if d > maxd then maxd = d end
        x[j] = nx
      end
    end
    st.sweep = st.sweep + 1
    if maxd < st.tol or st.sweep >= st.maxsweeps then st.done = true end
    count = count + 1
  end
  return st.done
end

function N.bvls_result(st)
  local resid, denom = 0, 0
  for r = 1, #st.M do
    local s = 0
    local row = st.M[r]
    for j = 1, st.n do s = s + row[j] * st.x[j] end
    local d = st.w[r] * (s - st.y[r])
    resid = resid + d * d
    denom = denom + (st.w[r] * st.y[r]) ^ 2
  end
  return { x = st.x, ident = st.ident, rel_residual = denom > 0 and sqrt(resid / denom) or 0, sweeps = st.sweep }
end

return N
