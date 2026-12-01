"""Genera el «payload» que el jugador pega en la pestaña AVANZADO de la GUI del mod (Factorio 1.1).

Lua no puede ejecutar Python ni leer ficheros, así que los resultados del motor viajan como UNA línea de JSON
que el jugador copia y pega; el mod la decodifica con game.json_to_table. El texto se limpia para la fuente de
Factorio (se sustituyen símbolos que podrían no tener glifo) y se acota en tamaño.
Esquema: docs/GUI.md (payload v1).
"""
from __future__ import annotations

import json
from typing import Any

import numpy as np

from . import svd as S
from .diagnose import Diagnosis, diagnose
from .io_schema import FactoryExport
from .matrices import FactoryModel, build_model, capacity_bounds
from .observed import efficiency_series
from .optimize import machines_needed, solve_max_throughput, solve_min_expansion
from .plan_report import levels_data, process_rows
from .scaling import equilibrate

PAYLOAD_VERSION = 1

_SUBST = {"←": "<-", "→": "->", "≈": "~", "≥": ">=", "≤": "<=", "×": "x", "·": "-", "κ": "cond", "σ": "s",
          "Σ": "suma", "η": "ef.", "Δ": "d", "⚠": "(!)", "ᵀ": "T", "∈": "en", "…": "...", "−": "-", "–": "-",
          "—": "-", "‖": "|", "ε": "eps", "∞": "inf", "≠": "!=", "°": "o", "’": "'", "“": '"', "”": '"'}


def gui_text(text: str) -> str:
    """Deja solo caracteres seguros para la fuente de Factorio (Latin-1: acentos y ñ se conservan)."""
    out = []
    for ch in text:
        if ch in _SUBST:
            out.append(_SUBST[ch])
        elif ord(ch) < 256:
            out.append(ch)
        else:
            out.append("?")
    return "".join(out)


def _clean(obj: Any) -> Any:
    if isinstance(obj, str):
        return gui_text(obj)
    if isinstance(obj, dict):
        return {k: _clean(v) for k, v in obj.items()}
    if isinstance(obj, (list, tuple)):
        return [_clean(v) for v in obj]
    if isinstance(obj, (float, np.floating)):
        return None if not np.isfinite(obj) else float(f"{float(obj):.6g}")
    if isinstance(obj, (np.integer,)):
        return int(obj)
    return obj


# ------------------------------------------------------------------ secciones
def _svd_section(model: FactoryModel, n_comp: int = 3) -> dict:
    A = model.A
    res = S.svd_analysis(A)
    sc = equilibrate(model)
    sres = S.svd_analysis(sc.As)
    m, n = A.shape
    ef = S.energy_fraction(sres)
    k95 = int(np.searchsorted(ef, 0.95 - 1e-12)) + 1
    deps = []
    N = S.null_space(res)
    for c in range(min(N.shape[1], 5)):
        v = N[:, c] / N[np.argmax(np.abs(N[:, c])), c]
        order = [j for j in np.argsort(-np.abs(v)) if abs(v[j]) > 1e-9][:6]
        deps.append("0 = " + " ".join(f"{v[j]:+.3g}*[{model.processes[j].label}]" for j in order))
    comps = []
    for k in range(min(n_comp, len(sres.S))):
        u, vv = sres.U[:, k], sres.Vt[k]
        flip = 1.0 if u[np.argmax(np.abs(u))] >= 0 else -1.0
        top_i = np.argsort(-np.abs(u))[:4]
        top_p = np.argsort(-np.abs(vv))[:4]
        comps.append({"k": k + 1, "sigma": float(sres.S[k]), "energy": float(sres.S[k] ** 2 / np.sum(sres.S ** 2)),
                      "items": [[model.items[i], round(float(flip * u[i]), 2)] for i in top_i],
                      "procs": [[model.processes[j].label, round(float(flip * vv[j]), 2)] for j in top_p]})
    reading = []
    if n > res.rank:
        reading.append(f"Rango {res.rank} < {n} procesos: hay {n - res.rank} dependencia(s) lineal(es) real(es) (rutas alternativas o ciclos).")
    else:
        reading.append(f"Rango columna completo ({res.rank}): ninguna receta es combinacion lineal de otras; no hay rutas alternativas redundantes.")
    reading.append(f"Condicionamiento: {res.cond_effective:.3g} sin escalar (depende de las unidades), {sres.cond_effective:.3g} equilibrado (el fiable).")
    reading.append(f"Se necesitan {k95} de {len(sres.S)} componentes para el 95 % de la energia: "
                   + ("la fabrica NO es comprimible en pocas direcciones." if k95 > 0.5 * len(sres.S) else "hay pocas direcciones dominantes."))
    reading.append("El SVD describe la estructura de la matriz; los cuellos de botella salen del diagnostico con datos reales.")
    return {"m": m, "n": n, "rank": res.rank, "tol": float(res.tol), "cond": float(res.cond_effective),
            "cond_scaled": float(sres.cond_effective), "k95": k95, "null_dim": n - res.rank,
            "left_null_dim": m - res.rank, "sv": [float(x) for x in sres.S], "comps": comps, "deps": deps, "reading": reading}


def _diag_section(diag: Diagnosis, max_findings: int) -> dict:
    findings = []
    for f in diag.findings[:max_findings]:
        findings.append({"c": f.category, "s": f.severity, "t": f.subject, "x": f.summary, "e": [e[:170] for e in f.evidence[:4]]})
    return {"notes": diag.notes, "findings": findings, "omitted": max(0, len(diag.findings) - max_findings), "chains": diag.chains[:6]}


def _opt_block(model, export, kind, spec, plan, availability) -> dict:
    title = (f"Maximizar {', '.join(spec)}" if kind == "max" else "Objetivo: " + ", ".join(f"{k} >= {v:g} ud/s" for k, v in spec.items()))
    block: dict[str, Any] = {"kind": kind, "title": title, "ok": bool(plan.feasible), "status": plan.status,
                             "msg": "" if plan.feasible else plan.message[:200]}
    if not plan.feasible:
        return block
    block["objective"] = float(plan.objective)
    block["violation"] = float(plan.max_violation)
    items = list(spec)
    block["levels"] = [levels_data(model, export, it, availability, (plan.objective * spec[it] if kind == "max" else spec[it])) for it in items]
    relevant = set(items) | {n for t, n, _ in plan.binding if t == "item"}
    rows = process_rows(model, plan, relevant)
    rows.sort(key=lambda r: (-(r["add"] > 0), -abs(r["delta"])))
    block["rows"] = rows[:14]
    if plan.extra is not None:
        block["machines"] = [{"p": lab, "n": cnt, "uv": uv, "kinds": kind_} for lab, uv, cnt, kind_ in machines_needed(model, plan.extra)]
    block["binding"] = [{"type": t, "name": n, "v": v} for t, n, v in plan.binding[:6]]
    return block


def build_payload(export: FactoryExport, targets: dict[str, float] | None = None, maximize: dict[str, float] | None = None,
                  availability: dict[str, float] | None = None, max_findings: int = 40) -> dict:
    model = build_model(export)
    diag = diagnose(export)
    series = efficiency_series(model, export)
    eff = series[-1][1].efficiency if series else None
    win = (export.stats.tick - export.stats_prev.tick) / 60.0 if (export.stats and export.stats_prev) else None
    sev = {s: sum(1 for f in diag.findings if f.severity == s) for s in ("alta", "media", "info")}
    causes = [[k, v] for k, v in diag.root_causes.items() if v != "consecuencia"][:8]
    payload = {
        "v": PAYLOAD_VERSION, "tick": export.tick, "surface": export.surface,
        "summary": {"machines": len(export.machines), "processes": len(model.processes), "items": len(model.items),
                    "window_s": win, "efficiency": eff, "n_alta": sev["alta"], "n_media": sev["media"], "n_info": sev["info"],
                    "causes": causes},
        "svd": _svd_section(model),
        "diag": _diag_section(diag, max_findings),
        "opt": [],
    }
    availability = availability or {}
    if maximize:
        payload["opt"].append(_opt_block(model, export, "max", maximize, solve_max_throughput(model, maximize, availability), availability))
    if targets:
        payload["opt"].append(_opt_block(model, export, "target", targets, solve_min_expansion(model, targets, availability), availability))
    return payload


def encode(payload: dict, max_bytes: int = 60000) -> str:
    """JSON en una línea, limpio para la fuente de Factorio y por debajo de ``max_bytes``.

    Si se pasa, recorta primero los hallazgos de menor severidad, luego las filas de optimización.
    """
    p = _clean(payload)
    dump = lambda: json.dumps(p, ensure_ascii=False, separators=(",", ":"))
    text = dump()
    while len(text.encode("utf-8")) > max_bytes and p["diag"]["findings"]:
        p["diag"]["findings"].pop()
        p["diag"]["omitted"] = p["diag"].get("omitted", 0) + 1
        text = dump()
    while len(text.encode("utf-8")) > max_bytes and any(b.get("rows") for b in p["opt"]):
        for b in p["opt"]:
            if b.get("rows"):
                b["rows"].pop()
        text = dump()
    if len(text.encode("utf-8")) > max_bytes:
        raise ValueError(f"el payload ({len(text)} bytes) supera --max-bytes={max_bytes} incluso recortado")
    return text
