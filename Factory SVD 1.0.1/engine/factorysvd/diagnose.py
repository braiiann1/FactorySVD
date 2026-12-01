"""MÓDULO A — Diagnóstico: cuellos de botella, recursos insuficientes, máquinas infrautilizadas,
desequilibrios, problemas de capacidad y evolución de la eficiencia.

Principio: el SVD describe la ESTRUCTURA de A (rango, dependencias); los cuellos de botella se diagnostican con
datos reales: estado de las máquinas, ingredientes que les faltan, estadísticas de producción e inventarios.
Cada hallazgo lleva su evidencia numérica; los umbrales son constantes de módulo, explícitas y ajustables.
"""
from __future__ import annotations

import math
from dataclasses import dataclass, field

import numpy as np

from .io_schema import FactoryExport
from .matrices import (BLOCKED_STATUSES, ENERGY_STATUSES, SHORTAGE_STATUSES, FactoryModel, build_model,
                       capacity_bounds, classify_items, observed_rates)
from .observed import efficiency_series, estimate_activity

STARVE_FRAC = 0.15      # fracción de la capacidad consumidora sin un ingrediente para considerarlo escaso
SATURATED = 0.70        # cuota de productores trabajando para considerarlos saturados
BLOCKED = 0.30          # cuota de productores con la salida llena
STARVED_PROD = 0.50     # cuota de productores sin ingredientes: la causa es aguas arriba
UNDERUSED = 0.30        # cuota de trabajo por debajo de la cual una receta está infrautilizada
NEAR_SAT = 0.85         # utilización observada de producción cercana al máximo
IMBALANCE_REL = 0.20    # |prod−cons| / max(prod, cons)
IMBALANCE_ABS = 0.05    # ud/s mínimas para considerar un desequilibrio
STOCK_USEFUL = 50       # unidades en cofres a partir de las cuales "hay stock" tiene sentido
FULL_CHEST = 0.05       # fracción de huecos libres por debajo de la cual un grupo de cofres está casi lleno
SHORT_WINDOW_S = 60.0

SEV_ORDER = {"alta": 0, "media": 1, "info": 2}


@dataclass(frozen=True)
class Finding:
    category: str          # cuello_de_botella | recurso_insuficiente | infrautilizada | desequilibrio | capacidad | logistica | eficiencia
    severity: str          # alta | media | info
    subject: str
    summary: str
    evidence: tuple[str, ...] = ()
    weight: float = 0.0     # impacto para ordenar dentro de una severidad (p. ej. capacidad afectada, u.v.)


@dataclass
class Diagnosis:
    findings: list[Finding] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    root_causes: dict[str, str] = field(default_factory=dict)      # ítem -> veredicto
    chains: list[str] = field(default_factory=list)


# ------------------------------------------------------------------ utilidades
def _share(d: dict[str, float], states, cap: float) -> float:
    return sum(v for k, v in d.items() if k in states) / cap if cap > 0 else 0.0


def _producers(model: FactoryModel, i: int):
    return [j for j in range(len(model.processes)) if model.A[i, j] > 0]


def _consumers(model: FactoryModel, i: int):
    return [j for j in range(len(model.processes)) if model.A[i, j] < 0]


def _is_provider(name: str) -> bool:
    return any(t in name for t in ("passive-provider", "active-provider", "storage"))


def _fmt(x: float) -> str:
    return f"{x:,.1f}".replace(",", " ")


# ------------------------------------------------------------------ escasez y causas raíz
def _scarcity(model, export, diag: Diagnosis, obs):
    inv = export.inventories
    has_missing = all(g.missing_capacity is not None for g in model.processes)
    if not has_missing:
        diag.notes.append("El export no trae 'ingredientes faltantes' (mod anterior a v0.2): no se puede atribuir la parada "
                          "de las máquinas a un ingrediente concreto; se omite el análisis de causa raíz.")
        return {}
    verdict: dict[str, str] = {}
    info: dict[str, dict] = {}
    for i, name in enumerate(model.items):
        cons = _consumers(model, i)
        if not cons:
            continue
        cons_cap = sum(model.processes[j].capacity for j in cons)
        starved = sum(model.processes[j].missing_capacity.get(name, 0.0) for j in cons)
        frac = starved / cons_cap if cons_cap > 0 else 0.0
        if starved <= 0 or frac < STARVE_FRAC:
            continue
        prod = _producers(model, i)
        ev = [f"{_fmt(starved)} u.v. de máquinas sin '{name}' ({frac:.0%} de la capacidad que lo consume)"]
        # demanda que esas máquinas absorberían a plena marcha (cota superior)
        demand = sum(model.processes[j].missing_capacity.get(name, 0.0) * -model.A[i, j] for j in cons)
        stock = inv.total(name) if inv else None
        if not prod:
            kind = "externo"
            if stock is not None and stock >= STOCK_USEFUL:
                ev.append(f"hay {_fmt(stock)} unidades en cofres, pero las máquinas no las reciben")
                diag.findings.append(Finding("logistica", "alta" if frac >= 0.5 else "media", name,
                    f"Hay stock de '{name}' pero las máquinas consumidoras se quedan sin él: problema de distribución (cintas/robots/inserters), no de producción.",
                    tuple(ev)))
                verdict[name] = "logistica"
            else:
                if obs and name in obs:
                    ev.append(f"suministro observado {obs[name][0]:.2f} ud/s frente a consumo {obs[name][1]:.2f} ud/s")
                if stock is not None:
                    ev.append(f"stock en cofres: {_fmt(stock)}")
                diag.findings.append(Finding("recurso_insuficiente", "alta" if frac >= 0.5 else "media", name,
                    f"'{name}' es una entrada externa y no llega en cantidad suficiente (minería/importación/logística de entrada).", tuple(ev)))
                verdict[name] = "externo"
            info[name] = {"starved": starved}
            continue
        pc = sum(model.processes[j].capacity for j in prod)
        work = sum(model.processes[j].status_capacity.get("working", 0.0) for j in prod) / pc
        blocked = sum(_share(model.processes[j].status_capacity, BLOCKED_STATUSES, model.processes[j].capacity) * model.processes[j].capacity for j in prod) / pc
        starv_p = sum(_share(model.processes[j].status_capacity, SHORTAGE_STATUSES, model.processes[j].capacity) * model.processes[j].capacity for j in prod) / pc
        energy = sum(_share(model.processes[j].status_capacity, ENERGY_STATUSES, model.processes[j].capacity) * model.processes[j].capacity for j in prod) / pc
        ev.append(f"productores: {work:.0%} trabajando, {starv_p:.0%} sin ingredientes, {blocked:.0%} con salida llena, {energy:.0%} sin energía/combustible")
        if energy >= 0.2:
            kind = "energia"
            diag.findings.append(Finding("cuello_de_botella", "alta", name,
                f"Los productores de '{name}' están parados por energía/combustible mientras otras máquinas lo necesitan.", tuple(ev)))
        elif starv_p >= STARVED_PROD:
            kind = "consecuencia"
            ups: dict[str, float] = {}
            for j in prod:
                for k, v in (model.processes[j].missing_capacity or {}).items():
                    if k != name:
                        ups[k] = ups.get(k, 0.0) + v
            top = sorted(ups.items(), key=lambda t: -t[1])[:3]
            ev.append("a los productores les falta: " + ", ".join(f"{k} ({_fmt(v)} u.v.)" for k, v in top))
            info[name] = {"upstream": [k for k, _ in top], "starved": starved}
        elif blocked >= BLOCKED:
            kind = "transporte"
            diag.findings.append(Finding("logistica", "alta", name,
                f"Los productores de '{name}' tienen la salida llena mientras sus consumidores no lo reciben: problema de transporte (cintas/inserters/prioridades).", tuple(ev)))
        elif work >= SATURATED:
            kind = "capacidad"
            best = max(prod, key=lambda j: model.A[i, j])
            g = model.processes[best]
            add_uv = demand / model.A[i, best]
            add_m = math.ceil(add_uv / g.max_speed - 1e-9)
            ev.append(f"demanda insatisfecha ≈ {demand:.2f} ud/s → ≈ {add_uv:.2f} u.v. más de '{g.label}' (≈ {add_m} máquinas de v={g.max_speed:g})")
            ev.append("estimación de primer orden: ampliar este proceso puede exigir ampliar los de aguas arriba (usa 'optimize --target')")
            diag.findings.append(Finding("cuello_de_botella", "alta", name,
                f"Cuello de botella de capacidad: los productores de '{name}' están saturados y aun así faltan unidades.", tuple(ev)))
            info[name] = {"starved": starved, "add_uv": add_uv, "add_m": add_m}
        else:
            kind = "parcial"
            diag.findings.append(Finding("cuello_de_botella", "media", name,
                f"La producción de '{name}' es insuficiente o intermitente: los productores no están saturados ni bloqueados ni sin ingredientes (revisar entrada/salida de cada máquina).", tuple(ev)))
        verdict[name] = kind
        info.setdefault(name, {"starved": starved})
    # cadenas de causalidad: sigue 'consecuencia' hasta una causa raíz
    for name, kind in verdict.items():
        if kind != "consecuencia":
            continue
        chain, cur, seen = [name], name, {name}
        while verdict.get(cur) == "consecuencia":
            nxt = next((k for k in info[cur]["upstream"] if k in verdict and k not in seen), None)
            if nxt is None:
                nxt = info[cur]["upstream"][0] if info[cur]["upstream"] else None
                if nxt:
                    chain.append(nxt)
                break
            chain.append(nxt); seen.add(nxt); cur = nxt
        root = chain[-1]
        diag.chains.append(" ← ".join(chain) + (f"   [causa raíz: {verdict[root]}]" if root in verdict else ""))
        diag.findings.append(Finding("cuello_de_botella", "media", name,
            f"'{name}' escasea como CONSECUENCIA de una escasez aguas arriba (no añadas capacidad aquí).",
            (" ← ".join(chain),)))
    diag.root_causes = verdict
    return verdict


# ------------------------------------------------------------------ infrautilización
def _underused(model, diag: Diagnosis, act):
    kinds = classify_items(model)
    for j, g in enumerate(model.processes):
        cap = g.capacity
        working = g.status_capacity.get("working", 0.0) / cap
        u_obs = act.utilization[j] if (act is not None and act.identified[j]) else None
        low_snap = working < UNDERUSED
        low_obs = u_obs is not None and u_obs < UNDERUSED * 0.67
        if not (low_snap or low_obs):
            continue
        blocked = _share(g.status_capacity, BLOCKED_STATUSES, cap)
        starved = _share(g.status_capacity, SHORTAGE_STATUSES, cap)
        energy = _share(g.status_capacity, ENERGY_STATUSES, cap)
        dom = max((("salida llena", blocked), ("sin ingredientes", starved), ("sin energía/combustible", energy)), key=lambda t: t[1])
        ev = [f"ahora trabajan {working:.0%} de {_fmt(cap)} u.v.; estados: " + ", ".join(f"{k}={v / cap:.0%}" for k, v in sorted(g.status_capacity.items(), key=lambda t: -t[1]))]
        if u_obs is not None:
            ev.append(f"utilización estimada con estadísticas: {u_obs:.0%} (≈ {_fmt(act.x[j])} u.v.)")
        elif act is not None:
            ev.append("utilización con estadísticas: no identificable (solo produce/consume fluidos, que no se exportan)")
        if energy >= 0.3:
            diag.findings.append(Finding("infrautilizada", "alta", g.label, f"'{g.label}' está parada por energía/combustible ({energy:.0%} de su capacidad).", tuple(ev), weight=cap))
        elif dom[0] == "salida llena" and blocked >= 0.3 and all(kinds[x.key] == "final" for x in g.products):
            diag.findings.append(Finding("infrautilizada", "info", g.label,
                f"'{g.label}' tiene la salida llena ({blocked:.0%}): su producto final no se retira (normal si ya tienes suficiente; si no, revisa el cofre/cinta de salida).",
                tuple(ev), weight=cap))
        elif dom[0] == "salida llena" and blocked >= 0.3:
            extra = ""
            if u_obs is not None:
                spare = cap - 1.3 * act.x[j]
                if spare >= g.max_speed:
                    extra = f" Capacidad sobrante estimada ≈ {int(spare // g.max_speed)} máquina(s) de v={g.max_speed:g} (con 30 % de margen)."
            diag.findings.append(Finding("infrautilizada", "media", g.label,
                f"'{g.label}' está bloqueada por salida llena ({blocked:.0%}): produce más de lo que se consume.{extra}", tuple(ev), weight=cap))
        elif dom[0] == "sin ingredientes" and starved >= 0.3:
            miss = sorted((g.missing_capacity or {}).items(), key=lambda t: -t[1])[:3]
            if miss:
                ev.append("les falta: " + ", ".join(f"{k} ({_fmt(v)} u.v.)" for k, v in miss))
            diag.findings.append(Finding("infrautilizada", "info", g.label, f"'{g.label}' está parada por falta de ingredientes ({starved:.0%}): es consecuencia, no un exceso de capacidad.", tuple(ev), weight=cap))
        else:
            diag.findings.append(Finding("infrautilizada", "info", g.label, f"'{g.label}' trabaja poco ({working:.0%}) sin una causa dominante en los estados.", tuple(ev), weight=cap))


# ------------------------------------------------------------------ desequilibrios y capacidad (estadísticas)
def _balance(model, export, diag: Diagnosis, obs):
    if obs is None:
        diag.notes.append("Sin dos snapshots de estadísticas (o con contadores reiniciados): no hay análisis de desequilibrios ni de saturación observada.")
        return
    win = (export.stats.tick - export.stats_prev.tick) / 60.0
    if win < SHORT_WINDOW_S:
        diag.notes.append(f"Ventana de observación corta ({win:.1f} s; resolución ≈ {1 / win:.3f} ud/s): las tasas de ítems lentos son poco fiables.")
    pos, neg = capacity_bounds(model)
    kinds = classify_items(model)
    inv, invp = export.inventories, export.inventories_prev
    for i, name in enumerate(model.items):
        if name not in obs:
            continue
        p, c = obs[name]
        flow = max(p, c)
        if pos[i] > 0 and p / pos[i] >= NEAR_SAT and p >= IMBALANCE_ABS:
            diag.findings.append(Finding("capacidad", "media", name,
                f"Los productores de '{name}' funcionan al {p / pos[i]:.0%} de su máximo: casi sin margen para crecer.",
                (f"producción observada {p:.2f} de {pos[i]:.2f} ud/s máx.",)))
        if kinds[name] == "final" and c == 0:
            continue
        if flow >= IMBALANCE_ABS and abs(p - c) / flow >= IMBALANCE_REL:
            ev = [f"producido {p:.3f} ud/s, consumido {c:.3f} ud/s (neto {p - c:+.3f})"]
            if c > p:
                stock = inv.total(name) if inv else None
                if stock is not None:
                    ev.append(f"stock en cofres {_fmt(stock)}" + (f" → se agotaría en ≈ {stock / (c - p) / 60:.0f} min a este ritmo" if stock > 0 else " (vacío)"))
                diag.findings.append(Finding("desequilibrio", "media", name,
                    f"Se consume más '{name}' del que se produce (déficit {c - p:.2f} ud/s): se está gastando stock, o lo consume algo fuera del modelo (crafteo manual, combustible).", tuple(ev)))
            else:
                if inv and invp and inv.tick > invp.tick:
                    dstock = (inv.total(name) - invp.total(name)) / ((inv.tick - invp.tick) / 60.0)
                    ev.append(f"variación de stock en cofres {dstock:+.3f} ud/s entre exports")
                diag.findings.append(Finding("desequilibrio", "info", name,
                    f"Se produce más '{name}' del que se consume (superávit {p - c:.2f} ud/s): se acumula o hay máquinas bloqueadas.", tuple(ev)))


# ------------------------------------------------------------------ logística de cofres
def _chests(export, diag: Diagnosis):
    inv = export.inventories
    if inv is None:
        diag.notes.append("El export no incluye inventarios de cofres (mod anterior a v0.2): se omite el análisis de stock y logística.")
        return
    requested: dict[str, float] = {}
    held: dict[str, float] = {}
    for g in inv.groups:
        if g.requests:
            for it, q in g.requests.items():
                requested[it] = requested.get(it, 0.0) + q
                held[it] = held.get(it, 0.0) + g.contents.get(it, 0.0)
    for it, q in sorted(requested.items()):
        unmet = q - held.get(it, 0.0)
        if unmet <= 0:
            continue
        supply = sum(g.contents.get(it, 0.0) for g in inv.groups if _is_provider(g.name))
        ev = (f"pedido {_fmt(q)}, en solicitantes {_fmt(held.get(it, 0.0))}, faltan {_fmt(unmet)}; stock en proveedores/almacén {_fmt(supply)}",)
        if supply >= unmet:
            diag.findings.append(Finding("logistica", "alta" if unmet / q >= 0.5 else "media", it,
                f"Los cofres solicitantes no están cubiertos aunque hay stock de '{it}' en la red: cuello logístico (robots insuficientes, cobertura o prioridades).", ev))
        else:
            diag.findings.append(Finding("recurso_insuficiente", "alta" if unmet / q >= 0.5 else "media", it,
                f"Los pedidos de '{it}' no se pueden cubrir: no hay stock suficiente en proveedores/almacén (falta producción).", ev))
    for g in inv.groups:
        if g.slots > 0 and g.empty_slots / g.slots < FULL_CHEST:
            diag.findings.append(Finding("logistica", "media", g.name,
                f"Los cofres '{g.name}' están casi llenos ({g.empty_slots}/{g.slots} huecos libres): riesgo de bloquear la producción que los alimenta.",
                (f"{g.count} cofres",)))


# ------------------------------------------------------------------ eficiencia en el tiempo
def _efficiency(model, export, diag: Diagnosis, act):
    series = efficiency_series(model, export)
    if not series:
        diag.notes.append("No hay ventanas de ≥ 60 s en el historial: no se puede estudiar la evolución de la eficiencia (¿mod v0.2 y partida abierta unos minutos?).")
        return None
    etas = [a.efficiency for _, a in series]
    ev = [f"t={t / 3600:.1f} min: η={a.efficiency:.1%} (ajuste: residuo relativo {a.rel_residual:.2f})" for t, a in series[-6:]]
    slope = None
    if len(series) >= 3:
        span_min = (series[-1][0] - series[0][0]) / 3600.0          # 60 ticks/s · 60 s/min
        per_min = float(np.polyfit(np.array([t for t, _ in series]) / 3600.0, etas, 1)[0])
        slope = per_min * 60.0                                        # fracción por hora de juego
        unit = f"{per_min * 100:+.2f} puntos porcentuales por minuto" if span_min < 120 else f"{slope * 100:+.1f} puntos porcentuales por hora"
        ev.append(f"tendencia (ajuste lineal sobre {span_min:.0f} min de juego): {unit}")
    elif len(series) == 2:
        ev.append(f"variación entre ventanas: {100 * (etas[-1] - etas[0]):+.1f} puntos porcentuales")
    diag.findings.append(Finding("eficiencia", "info", "global",
        f"Eficiencia = fracción de la capacidad instalada realmente usada: {etas[-1]:.1%} en la última ventana.", tuple(ev)))
    return slope


# ------------------------------------------------------------------ API
def diagnose(export: FactoryExport) -> Diagnosis:
    model = build_model(export)
    diag = Diagnosis()
    obs = observed_rates(export)
    act = None
    if obs is not None:
        try:
            act = estimate_activity(model, obs)
            if act.rel_residual > 0.5:
                diag.notes.append(f"El modelo explica mal las tasas observadas (residuo relativo {act.rel_residual:.2f}): la utilización estimada es poco fiable.")
        except ValueError:
            act = None
    _scarcity(model, export, diag, obs)
    _underused(model, diag, act)
    _balance(model, export, diag, obs)
    _chests(export, diag)
    _efficiency(model, export, diag, act)
    diag.findings.sort(key=lambda f: (SEV_ORDER[f.severity], f.category, -f.weight, f.subject))
    return diag


_TITLES = {"cuello_de_botella": "CUELLOS DE BOTELLA", "recurso_insuficiente": "RECURSOS INSUFICIENTES",
           "logistica": "LOGÍSTICA / DISTRIBUCIÓN", "infrautilizada": "MÁQUINAS INFRAUTILIZADAS",
           "desequilibrio": "DESEQUILIBRIOS PRODUCCIÓN/CONSUMO", "capacidad": "CAPACIDAD",
           "eficiencia": "EFICIENCIA"}


def format_report(diag: Diagnosis, max_per_cat: int = 12) -> str:
    out = ["== DIAGNÓSTICO =="]
    if diag.notes:
        out += ["", "Avisos sobre los datos:"] + [f"  • {n}" for n in diag.notes]
    for cat, title in _TITLES.items():
        fs = [f for f in diag.findings if f.category == cat]
        if not fs:
            continue
        out += ["", f"-- {title} ({len(fs)}) --"]
        for f in fs[:max_per_cat]:
            out.append(f"  [{f.severity.upper()}] {f.subject}: {f.summary}")
            out += [f"        · {e}" for e in f.evidence]
        if len(fs) > max_per_cat:
            out.append(f"  … y {len(fs) - max_per_cat} más")
    if not diag.findings:
        out.append("\nSin hallazgos con los datos disponibles.")
    out += ["", "Nota: la parada de una máquina es una foto instantánea; confirma los hallazgos con varios exports."]
    return "\n".join(out)
