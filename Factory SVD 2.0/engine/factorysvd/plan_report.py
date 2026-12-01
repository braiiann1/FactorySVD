"""Informes legibles de los planes de optimización (comparación actual vs recomendado, con explicación)."""
from __future__ import annotations

import math

import numpy as np

from .io_schema import FactoryExport
from .matrices import FactoryModel, capacity_bounds, current_activity, observed_rates
from .optimize import Plan, machines_needed, solve_max_throughput


def levels_data(model: FactoryModel, export: FactoryExport, item: str, availability, recommended: float | None) -> dict:
    """Las cuatro cantidades que NO deben confundirse (teórica, máxima posible, observada, recomendada) + foto."""
    i = model.item_index(item)
    pos, _ = capacity_bounds(model)
    obs = observed_rates(export)
    mx = solve_max_throughput(model, {item: 1.0}, availability)
    return {
        "item": item,
        "theoretical": float(pos[i]),
        "max_possible": float(mx.objective) if mx.feasible else None,
        "observed": float(obs[item][0]) if obs and item in obs else None,
        "snapshot": float(np.clip(model.A, 0, None)[i] @ current_activity(model)),
        "recommended": recommended,
    }


def _levels(model: FactoryModel, export: FactoryExport, item: str, availability, recommended: float | None) -> list[str]:
    """Las cuatro cantidades que NO deben confundirse, para un ítem, en ud/s."""
    d = levels_data(model, export, item, availability, recommended)
    pos_i, snap, obs_i, mx_i = d["theoretical"], d["snapshot"], d["observed"], d["max_possible"]
    obs = {item: (obs_i, 0.0)} if obs_i is not None else None
    mx = type("MX", (), {"feasible": mx_i is not None, "objective": mx_i})()
    i = 0
    pos = [pos_i]
    lines = [f"  Producción de '{item}' (ud/s):",
             f"    teórica (placa, todos al 100 %, sin limitar entradas) : {pos[i]:9.3f}",
             f"    máxima posible (capacidad + materias primas)          : "
             + (f"{mx.objective:9.3f}" if mx.feasible else "   (no calculable)"),
             f"    real observada (estadísticas entre dos exports)       : "
             + (f"{obs[item][0]:9.3f}" if obs and item in obs else "        -  (hace falta un segundo export)"),
             f"    foto instantánea (máquinas 'working' ahora mismo)     : {snap:9.3f}"]
    if recommended is not None:
        lines.append(f"    recomendada / objetivo                                : {recommended:9.3f}")
    if obs and item in obs and mx.feasible and obs[item][0] > mx.objective * (1 + 1e-6) + 1e-9:
        lines.append("    ⚠ la observada supera la máxima sostenible: se están consumiendo reservas (inventarios/buffers)"
                     " o los datos no son estacionarios.")
    return lines


def process_rows(model: FactoryModel, plan: Plan, relevant_items: set[str]) -> list[dict]:
    """Cambios por proceso (actual vs recomendado) con su motivo; solo los relevantes."""
    cur = current_activity(model)
    rows = []
    extra = plan.extra if plan.extra is not None else np.zeros(len(model.processes))
    for j, g in enumerate(model.processes):
        x = plan.x[j]
        if x < 1e-9 and cur[j] < 1e-9:
            continue
        d = x - cur[j]
        if abs(d) < 0.05 * max(cur[j], x, 1e-9) and extra[j] < 1e-9:
            continue
        outs = [s.key for s in g.products if s.key in relevant_items]
        if extra[j] > 1e-9:
            why = "cuello de botella: capacidad insuficiente" + (f" para {', '.join(outs)}" if outs else "")
        elif d > 0:
            why = "debe subir" + (f" para producir {', '.join(outs)}" if outs else " (alimenta otros procesos)")
        elif x < 1e-9:
            why = "no hace falta para este objetivo"
        else:
            why = "puede bajar sin afectar al objetivo"
        rows.append({"process": g.label, "cap": float(g.capacity), "now": float(cur[j]), "rec": float(x),
                     "delta": float(d), "add": float(extra[j]) if extra[j] > 1e-9 else 0.0, "why": why})
    return rows


def _process_table(model: FactoryModel, plan: Plan, relevant_items: set[str]) -> list[str]:
    lines = [f"  {'proceso':<30}{'cap':>8}{'ahora':>8}{'recom.':>8}{'Δ':>8}{'ampliar':>9}  motivo"]
    for r in process_rows(model, plan, relevant_items):
        add = f"+{r['add']:.2f}" if r["add"] > 0 else ""
        lines.append(f"  {r['process']:<30}{r['cap']:>8.2f}{r['now']:>8.2f}{r['rec']:>8.2f}{r['delta']:>+8.2f}{add:>9}  {r['why']}")
    return lines


_NOTE = ("  Nota: el plan optimiza SOLO el objetivo indicado. Un proceso a 0 significa «no hace falta para esto», "
         "no «apágalo»: puede fabricar otros productos que sí necesitas.")


def describe_expansion(model, export, plan: Plan, targets, availability) -> str:
    out = [f"== Objetivo: {', '.join(f'{k} ≥ {v:g} ud/s' for k, v in targets.items())} =="]
    if not plan.feasible:
        out.append(f"  NO FACTIBLE ({plan.status}): {plan.message}")
        out.append("  (no se propone ninguna configuración: violaría recursos o capacidad)")
        return "\n".join(out)
    out.append(f"  Factible (verificado: violación máxima {plan.max_violation:.1e}). Ampliación mínima total: "
               f"{plan.objective:.2f} unidades de velocidad.")
    for k in targets:
        out += _levels(model, export, k, availability, targets[k])
    out.append("")
    out += _process_table(model, plan, set(targets) | {n for t, n, _ in plan.binding if t == "item"})
    need = machines_needed(model, plan.extra)
    out.append("")
    if need:
        out.append(_NOTE)
        out.append("  Máquinas adicionales (del tipo más rápido ya presente en cada proceso):")
        for label, e, cnt, kind in need:
            out.append(f"    + {cnt} para '{label}'  ({e:.2f} u.v. a añadir; tipos actuales: {kind})")
    else:
        out.append("  La capacidad actual basta: no hacen falta máquinas adicionales (sí puede cambiar la actividad).")
    lim = [(n, v) for t, n, v in plan.binding if t == "item" and n not in targets][:5]
    if lim:
        out.append("  Ítems que condicionan la solución (precio sombra = coste marginal en u.v. por ud/s extra):")
        out += [f"    {n:<26}{v:8.3f}" for n, v in lim]
    return "\n".join(out)


def describe_max(model, export, plan: Plan, direction, availability) -> str:
    out = [f"== Producción máxima posible de: {', '.join(f'{k} (peso {w:g})' for k, w in direction.items())} =="]
    if not plan.feasible:
        out.append(f"  NO FACTIBLE ({plan.status}): {plan.message}")
        return "\n".join(out)
    out.append(f"  t* = {plan.objective:.4f} (verificado: violación máxima {plan.max_violation:.1e})")
    for k in direction:
        out += _levels(model, export, k, availability, plan.objective * direction[k])
    out.append("")
    out += _process_table(model, plan, set(direction) | {n for t, n, _ in plan.binding if t == "item"})
    out.append("")
    out.append(_NOTE)
    caps = [(n, v) for t, n, v in plan.binding if t == "capacidad"][:6]
    if caps:
        out.append("")
        out.append("  Qué limita el máximo (precio sombra = t extra por cada unidad de velocidad añadida):")
        out += [f"    {n:<30}{v:8.4f}" for n, v in caps]
    else:
        out.append("\n  Ninguna capacidad de proceso está saturada: el límite son los ítems/materias primas.")
    return "\n".join(out)
