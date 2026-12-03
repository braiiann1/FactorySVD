"""Informe de texto del análisis (prototipo Fase 1: matriz + SVD + balance de capacidad)."""
from __future__ import annotations

import numpy as np

from . import svd as S
from .io_schema import FactoryExport
from .matrices import FactoryModel, build_model, capacity_bounds, observed_rates
from .scaling import equilibrate

_NULL_EPS = 1e-9
_MAX_TERMS = 8
_MAX_VECTORS = 5


def _null_relations(model: FactoryModel, res: S.SVDResult) -> list[str]:
    """Describe cada vector del núcleo de A en términos de procesos (normalizado a su mayor coeficiente)."""
    lines = []
    N = S.null_space(res)
    for c in range(min(N.shape[1], _MAX_VECTORS)):
        v = N[:, c]
        v = v / v[np.argmax(np.abs(v))]
        order = [j for j in np.argsort(-np.abs(v)) if abs(v[j]) > _NULL_EPS]
        terms = [f"{v[j]:+.3g}·[{model.processes[j].label}]" for j in order[:_MAX_TERMS]]
        more = f" … (+{len(order) - _MAX_TERMS} términos)" if len(order) > _MAX_TERMS else ""
        lines.append("  0 = " + " ".join(terms) + more)
    return lines


def analyze(export: FactoryExport, rtol: float | None = None) -> tuple[FactoryModel, S.SVDResult, str]:
    model = build_model(export)
    res = S.svd_analysis(model.A, rtol)
    m, n = model.A.shape
    out: list[str] = []
    w = out.append

    w(f"FactorySVD — superficie '{export.surface}', tick {export.tick}, Factorio {export.game_version}")
    w(f"Máquinas con receta: {len(export.machines)}  |  procesos = receta×productividad (columnas) n={n}  |  ítems (filas) m={m}")
    if export.skipped:
        w("Omitidas: " + ", ".join(f"{k}={v}" for k, v in export.skipped.items()))
    w("")
    w("== Procesos ==")
    for j, g in enumerate(model.processes):
        sc = ", ".join(f"{k}:{v}" for k, v in sorted(g.status_counts.items()))
        en = ", ".join(f"{k}×{v}" for k, v in sorted(g.entities.items()))
        w(f"  [{j}] {g.label}  cap={g.capacity:g}  ({en})  [{sc}]")
    w("")
    w("== SVD de A = U Σ Vᵀ ==")
    if len(res.S) <= 12:
        w(f"  Valores singulares: {np.array2string(res.S, precision=5, max_line_width=100)}")
    else:
        w(f"  Valores singulares: {len(res.S)} en total; mayores {np.array2string(res.S[:5], precision=4)} … "
          f"menores {np.array2string(res.S[-3:], precision=3)}")
    w(f"  Umbral numérico: {res.tol:.3e}  ->  rango numérico r = {res.rank} (de min(m,n) = {min(m, n)})")
    w(f"  Condicionamiento efectivo σ1/σr = {res.cond_effective:.4g}   κ2(A) = {res.cond_2:.4g}")
    sres = S.svd_analysis(equilibrate(model).As)
    w(f"  Tras equilibrar (filas por flujo máx., columnas por capacidad): rango = {sres.rank}, "
      f"σ1/σr = {sres.cond_effective:.4g}  (κ sin escalar depende de las unidades; este no)")
    ef = S.energy_fraction(res)
    marks = [k for k in (1, 2, 3, 5, 10) if k <= len(ef)]
    w("  Energía acumulada (‖A‖_F²): " + ", ".join(f"k={k}: {100 * ef[k - 1]:.2f}%" for k in marks)
      + "".join(f", {int(100 * q)}% con k={int(np.searchsorted(ef, q - 1e-12)) + 1}" for q in (0.95, 0.99) if len(ef)))
    if n > res.rank:
        w(f"  Dependencias lineales entre procesos (dim ker A = {n - res.rank}); rutas alternativas o ciclos:")
        out.extend(_null_relations(model, res))
        if n - res.rank > _MAX_VECTORS:
            w(f"  (mostrados {_MAX_VECTORS} de {n - res.rank}; la base del núcleo no es única)")
    else:
        w("  Los procesos son linealmente independientes (A tiene rango columna completo).")
    left = S.left_null_space(res)
    w(f"  dim ker Aᵀ = {left.shape[1]} (filas de ítems linealmente dependientes, p. ej. un mineral que solo consume una receta)")
    w("")

    pos, neg = capacity_bounds(model)
    obs = observed_rates(export)
    w("== Capacidad teórica (todas las máquinas al 100 %) vs observado, ud/s ==")
    w("   cons/prod > 1: los consumidores podrían gastar más de lo que los productores pueden dar si todos")
    w("   funcionaran a la vez (informativo: en la práctica casi nunca lo hacen).")
    if obs is not None:
        win = (export.stats.tick - export.stats_prev.tick) / 60.0
        w(f"  Ventana de observación: {win:.1f} s (ticks {export.stats_prev.tick} → {export.stats.tick})")
        if win < 60:
            w(f"  ⚠ ventana corta: los contadores son enteros, resolución ≈ {1 / win:.3f} ud/s; poco fiable para ítems lentos.")
    w(f"  {'ítem':<22}{'prod.máx':>10}{'cons.máx':>10}{'cons/prod':>10}{'prod.obs':>10}{'cons.obs':>10}{'util.prod':>10}  nota")
    for i, name in enumerate(model.items):
        po = f"{obs[name][0]:.3f}" if obs and name in obs else "-"
        co = f"{obs[name][1]:.3f}" if obs and name in obs else "-"
        note = "entrada externa" if pos[i] == 0 else ""
        ratio = f"{neg[i] / pos[i]:.2f}" if pos[i] > 0 else "-"
        util = f"{obs[name][0] / pos[i]:.0%}" if obs and name in obs and pos[i] > 0 else "-"
        w(f"  {name:<22}{pos[i]:>10.3f}{neg[i]:>10.3f}{ratio:>10}{po:>10}{co:>10}{util:>10}  {note}")
    if obs is None:
        w("  (sin dos snapshots de estadísticas: no hay tasas observadas)")
    w("")
    w("Nota: el SVD describe la estructura de A; los cuellos de botella se diagnostican con")
    w("utilización/estados/inventarios (Fase 4), no con los valores singulares.")
    return model, res, "\n".join(out)
