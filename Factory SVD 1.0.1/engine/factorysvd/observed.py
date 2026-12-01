"""Actividad REAL estimada a partir de las estadísticas de producción (no de una foto de estados).

Con tasas observadas (producido p_i y consumido c_i por ítem) se resuelve, por mínimos cuadrados acotados,

    min ‖ W ( [A⁺; A⁻] x − [p; c] ) ‖²   s.t. 0 ≤ x ≤ cap

donde A⁺ = parte positiva de A (producción) y A⁻ = parte negativa cambiada de signo (consumo).
Solo se usan filas con sentido: producción de ítems que algún proceso del modelo produce y consumo de ítems
que algún proceso consume (la minería, el crafteo manual, etc. quedan fuera del modelo). Peso por fila: 1/flujo máx.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np
from scipy.optimize import lsq_linear

from .io_schema import FactoryExport, Stats
from .matrices import FactoryModel, capacity_bounds


@dataclass(frozen=True)
class Activity:
    x: np.ndarray            # unidades de velocidad realmente usadas por proceso (NaN si no identificable)
    utilization: np.ndarray  # x / cap (NaN si no identificable)
    identified: np.ndarray   # bool: el proceso aparece en alguna fila observable (p. ej. no lo es una receta solo de fluidos)
    efficiency: float        # Σ x / Σ cap sobre los procesos identificables
    rel_residual: float      # ‖W r‖ / ‖W y‖: calidad del ajuste (0 = el modelo explica las tasas)
    rows: int


def rates_between(a: Stats, b: Stats) -> dict[str, tuple[float, float]] | None:
    """Tasas (producido, consumido) en ud/s entre dos snapshots acumulados; None si no son comparables."""
    if b.tick <= a.tick:
        return None
    dt = (b.tick - a.tick) / 60.0
    out = {}
    for name in set(a.produced) | set(a.consumed) | set(b.produced) | set(b.consumed):
        dp = b.produced.get(name, 0.0) - a.produced.get(name, 0.0)
        dc = b.consumed.get(name, 0.0) - a.consumed.get(name, 0.0)
        if dp < 0 or dc < 0:
            return None
        out[name] = (dp / dt, dc / dt)
    return out


def estimate_activity(model: FactoryModel, rates: dict[str, tuple[float, float]]) -> Activity:
    pos, neg = capacity_bounds(model)
    Ap, An = np.clip(model.A, 0, None), np.clip(-model.A, 0, None)
    rows, y, w = [], [], []
    for i, name in enumerate(model.items):
        if name not in rates:
            continue
        p, c = rates[name]
        if pos[i] > 0:
            rows.append(Ap[i]); y.append(p); w.append(1.0 / pos[i])
        if neg[i] > 0:
            rows.append(An[i]); y.append(c); w.append(1.0 / neg[i])
    if not rows:
        raise ValueError("no hay filas observables para estimar la actividad")
    M, y, w = np.array(rows), np.array(y), np.array(w)
    res = lsq_linear(w[:, None] * M, w * y, bounds=(0.0, model.capacity), method="bvls")
    x = np.clip(res.x, 0.0, model.capacity)
    resid = np.linalg.norm(w * (M @ x - y))
    denom = np.linalg.norm(w * y)
    ident = np.any(M != 0, axis=0)
    x = np.where(ident, x, np.nan)
    util = np.where(ident, x / np.where(model.capacity > 0, model.capacity, 1.0), np.nan)
    eff = float(np.nansum(x) / model.capacity[ident].sum()) if ident.any() else float("nan")
    return Activity(x, util, ident, eff, float(resid / denom) if denom > 0 else 0.0, len(rows))


def efficiency_series(model: FactoryModel, export: FactoryExport, min_window_s: float = 60.0):
    """Eficiencia global por ventanas consecutivas no solapadas (historial + snapshot actual).

    Devuelve lista de (tick_medio, Activity). Ventanas más cortas que ``min_window_s`` se ignoran:
    los contadores son enteros y las tasas serían ruido.
    """
    samples = list(export.history)
    if export.stats_prev is not None and (not samples or export.stats_prev.tick > samples[-1].tick):
        samples.append(export.stats_prev)
    if export.stats is not None:
        samples.append(export.stats)
    samples = sorted({s.tick: s for s in samples}.values(), key=lambda s: s.tick)
    out, i = [], 0
    while i < len(samples) - 1:
        j = next((k for k in range(i + 1, len(samples)) if (samples[k].tick - samples[i].tick) / 60.0 >= min_window_s), None)
        if j is None:
            break
        rates = rates_between(samples[i], samples[j])  # un contador que baja (recarga) invalida la ventana
        if rates is not None:
            try:
                out.append(((samples[i].tick + samples[j].tick) // 2, estimate_activity(model, rates)))
            except ValueError:
                pass
        i = j
    return out
