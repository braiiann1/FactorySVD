"""Optimización de la producción (Fase 2).

Modelo: x ∈ R^n_{≥0} (unidades de velocidad activas por proceso), balance neto  net = A x.

Restricciones comunes (por ítem i):
  * ítem con objetivo        : net_i ≥ objetivo_i
  * ítem externo (sin productor en el modelo; materia prima): net_i ≥ −disponibilidad_i
                               (sin restricción si la disponibilidad es infinita)
  * resto (intermedios/finales): net_i ≥ 0   (no se puede gastar más de lo producido)
  * capacidad: 0 ≤ x_j ≤ cap_j  (o x_j ≤ cap_j + e_j al estudiar ampliaciones)

Tres problemas:
  * solve_lsq          min ‖W(Ax−b)‖²  con 0 ≤ x ≤ cap          (formulación de partida; scipy lsq_linear)
  * solve_max_throughput  max t  tal que net_k ≥ t·d_k            (producción máxima posible; linprog/HiGHS)
  * solve_min_expansion   min Σ w_j e_j  alcanzando los objetivos (ampliación mínima; linprog/HiGHS)

Toda solución se VERIFICA a posteriori contra las restricciones; ``feasible`` solo es True si las
cumple dentro de tolerancia. Nunca se presenta como factible algo que viole capacidad o recursos.
"""
from __future__ import annotations

import math
from dataclasses import dataclass, field

import numpy as np
from scipy.optimize import linprog, lsq_linear

from .matrices import FactoryModel, capacity_bounds, classify_items

INF = math.inf
_TOL = 1e-6


@dataclass(frozen=True)
class Plan:
    status: str                      # optimal | infeasible | unbounded | error
    feasible: bool                   # verificado a posteriori contra TODAS las restricciones
    objective: float | None          # t (throughput) o Σ ampliación (speed units)
    x: np.ndarray | None             # actividad por proceso (unidades de velocidad)
    extra: np.ndarray | None         # ampliación por proceso (solo solve_min_expansion)
    net: np.ndarray | None           # A x
    max_violation: float             # peor violación de restricciones (≥ 0)
    binding: list[tuple[str, str, float]] = field(default_factory=list)  # (tipo, nombre, precio sombra)
    message: str = ""


# ---------------------------------------------------------------- construcción de restricciones
def _lower_bounds(model: FactoryModel, targets: dict[str, float], availability: dict[str, float] | None):
    """Cota inferior del balance neto de cada ítem (−inf = sin restricción)."""
    for name in targets:
        if name not in model.items:
            raise KeyError(f"ítem desconocido en objetivos: {name!r}")
    kinds = classify_items(model)
    lo = np.zeros(len(model.items))
    for i, name in enumerate(model.items):
        if name in targets:
            lo[i] = targets[name]
        elif kinds[name] == "external":
            avail = (availability or {}).get(name, INF)
            lo[i] = -INF if math.isinf(avail) else -avail
    return lo


def _verify(model: FactoryModel, x: np.ndarray, lo: np.ndarray, upper: np.ndarray, d_t: np.ndarray | None = None):
    """Peor violación de: x ≥ 0, x ≤ upper, net ≥ lo (− d_t si se da)."""
    net = model.A @ x
    lo_eff = lo if d_t is None else lo + d_t
    finite = np.isfinite(lo_eff)
    v_net = np.max(np.maximum(lo_eff[finite] - net[finite], 0.0)) if finite.any() else 0.0
    v_neg = np.max(np.maximum(-x, 0.0))
    v_cap = np.max(np.maximum(x - upper, 0.0)) if np.isfinite(upper).any() else 0.0
    return float(max(v_net, v_neg, v_cap)), net


def _binding(model: FactoryModel, row_marg, ub_marg, rows_items, tol=1e-9):
    out = []
    if row_marg is not None:
        for k, i in enumerate(rows_items):
            if abs(row_marg[k]) > tol:
                out.append(("item", model.items[i], float(-row_marg[k])))
    if ub_marg is not None:
        for j, m in enumerate(ub_marg[: len(model.processes)]):
            if abs(m) > tol:
                out.append(("capacidad", model.processes[j].label, float(-m)))
    out.sort(key=lambda t: -abs(t[2]))
    return out


# ---------------------------------------------------------------- mínimos cuadrados con cotas
def solve_lsq(model: FactoryModel, b: np.ndarray, row_weights: np.ndarray | None = None) -> Plan:
    """min ‖W(Ax−b)‖₂²  con 0 ≤ x ≤ cap. W por defecto = 1/flujo máx. del ítem (equilibrado)."""
    b = np.asarray(b, dtype=float)
    if b.shape != (len(model.items),):
        raise ValueError("b debe tener una entrada por ítem")
    if row_weights is None:
        pos, neg = capacity_bounds(model)
        scale = np.maximum(np.maximum(pos, neg), 1e-12)
        row_weights = 1.0 / scale
    W = np.asarray(row_weights, dtype=float)
    res = lsq_linear(W[:, None] * model.A, W * b, bounds=(0.0, model.capacity), method="bvls")
    x = np.clip(res.x, 0.0, model.capacity)
    viol, net = _verify(model, x, np.full(len(model.items), -INF), model.capacity)
    return Plan("optimal" if res.success else "error", viol <= _TOL, float(np.linalg.norm(W * (model.A @ x - b))),
                x, None, net, viol, message="x acotado a [0, cap]; el residuo ≠ 0 indica que b no es alcanzable")


# ---------------------------------------------------------------- producción máxima posible
def solve_max_throughput(model: FactoryModel, direction: dict[str, float],
                         availability: dict[str, float] | None = None,
                         fixed_targets: dict[str, float] | None = None) -> Plan:
    """max t  s.t.  net_k ≥ t·d_k (k ∈ dirección),  restricciones comunes,  0 ≤ x ≤ cap."""
    n, m = len(model.processes), len(model.items)
    if not direction or any(w <= 0 for w in direction.values()):
        raise ValueError("direction debe tener pesos positivos")
    lo = _lower_bounds(model, {**(fixed_targets or {}), **{k: 0.0 for k in direction}}, availability)
    d = np.zeros(m)
    for k, w in direction.items():
        d[model.item_index(k)] = w
    rows = [i for i in range(m) if np.isfinite(lo[i])]
    # -(A x) + t d ≤ -lo
    A_ub = np.hstack([-model.A[rows], d[rows, None]])
    b_ub = -lo[rows]
    c = np.zeros(n + 1); c[-1] = -1.0
    bounds = [(0.0, float(cj)) for cj in model.capacity] + [(0.0, None)]
    r = linprog(c, A_ub=A_ub, b_ub=b_ub, bounds=bounds, method="highs")
    if r.status != 0:
        st = {2: "infeasible", 3: "unbounded"}.get(r.status, "error")
        return Plan(st, False, None, None, None, None, INF, message=r.message)
    x, t = r.x[:n], float(r.x[-1])
    # Etapa 2 (lexicográfica): con t* fijado, el LP es degenerado y cualquier actividad sobrante es "óptima".
    # Se minimiza la actividad total para que solo suban los procesos que hacen falta de verdad.
    t_fix = t * (1 - 1e-9)
    r2 = linprog(np.ones(n), A_ub=A_ub[:, :n], b_ub=b_ub - A_ub[:, n] * t_fix,
                 bounds=[(0.0, float(cj)) for cj in model.capacity], method="highs")
    if r2.status == 0:
        x = r2.x
    viol, net = _verify(model, x, lo, model.capacity, d_t=t_fix * d)
    bind = _binding(model, r.ineqlin.marginals, r.upper.marginals, rows)
    return Plan("optimal", viol <= _TOL, t, x, None, net, viol, bind,
                message=f"t = tasa máxima alcanzable de la mezcla objetivo (ud/s por unidad de peso)")


# ---------------------------------------------------------------- ampliación mínima
def solve_min_expansion(model: FactoryModel, targets: dict[str, float],
                        availability: dict[str, float] | None = None,
                        weights: np.ndarray | None = None) -> Plan:
    """min Σ w_j e_j  s.t.  net ≥ objetivos,  x_j ≤ cap_j + e_j,  x, e ≥ 0.

    e_j = unidades de velocidad que habría que AÑADIR al proceso j (0 si la capacidad actual basta).
    """
    n, m = len(model.processes), len(model.items)
    if not targets:
        raise ValueError("indica al menos un objetivo")
    lo = _lower_bounds(model, targets, availability)
    rows = [i for i in range(m) if np.isfinite(lo[i])]
    w = np.ones(n) if weights is None else np.asarray(weights, dtype=float)
    # filas: -(A x) ≤ -lo ;  x - e ≤ cap
    A1 = np.hstack([-model.A[rows], np.zeros((len(rows), n))])
    A2 = np.hstack([np.eye(n), -np.eye(n)])
    A_ub = np.vstack([A1, A2])
    b_ub = np.concatenate([-lo[rows], model.capacity])
    c = np.concatenate([np.zeros(n), w])
    r = linprog(c, A_ub=A_ub, b_ub=b_ub, bounds=[(0.0, None)] * (2 * n), method="highs")
    if r.status != 0:
        st = {2: "infeasible", 3: "unbounded"}.get(r.status, "error")
        return Plan(st, False, None, None, None, None, INF,
                    message="los objetivos no son alcanzables con las materias primas disponibles" if st == "infeasible" else r.message)
    x, e = r.x[:n], r.x[n:]
    best = float(w @ e)
    # Etapa 2: con la ampliación mínima fijada, minimizar la actividad total (evita procesos activos innecesarios)
    A_ub2 = np.vstack([A_ub, np.concatenate([np.zeros(n), w])[None, :]])
    b_ub2 = np.concatenate([b_ub, [best + 1e-9 * max(1.0, best)]])
    r2 = linprog(np.concatenate([np.ones(n), np.zeros(n)]), A_ub=A_ub2, b_ub=b_ub2,
                 bounds=[(0.0, None)] * (2 * n), method="highs")
    if r2.status == 0:
        x = r2.x[:n]
    e = np.maximum(x - model.capacity, 0.0)
    e = np.where(e < 1e-9, 0.0, e)
    viol, net = _verify(model, x, lo, np.full(n, INF))
    viol = max(viol, float(np.max(np.maximum(x - model.capacity - e, 0.0))))
    m_rows = r.ineqlin.marginals
    bind = _binding(model, m_rows[: len(rows)], None, rows)
    return Plan("optimal", viol <= _TOL, float(w @ e), x, e, net, viol, bind,
                message="e = unidades de velocidad a añadir por proceso")


# ---------------------------------------------------------------- utilidades de interpretación
def machines_needed(model: FactoryModel, extra: np.ndarray) -> list[tuple[str, float, int, str]]:
    """(proceso, speed-units extra, nº de máquinas del tipo más rápido existente, tipo)."""
    out = []
    for g, e in zip(model.processes, extra):
        if e > 1e-9:
            kind = ", ".join(sorted(g.entities))
            out.append((g.label, float(e), int(math.ceil(e / g.max_speed - 1e-9)), kind))
    return out


def physical_violations(model: FactoryModel, x: np.ndarray) -> dict[str, int | float]:
    """Cuántas componentes de x son físicamente imposibles (negativas o por encima de la capacidad)."""
    x = np.asarray(x, dtype=float)
    return {
        "negativas": int(np.sum(x < -_TOL)),
        "sobre_capacidad": int(np.sum(x > model.capacity * (1 + 1e-9) + _TOL)),
        "peor_exceso_rel": float(np.max(np.maximum(x / np.maximum(model.capacity, 1e-12) - 1, 0.0))),
    }
