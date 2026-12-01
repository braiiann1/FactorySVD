"""Esquema de intercambio Lua -> Python (JSON, schema_version = 1).

El mod escribe el fichero con ``helpers.write_file`` en ``script-output/factorysvd/``.
Este módulo lo valida y lo convierte en dataclasses. Documentación: docs/DATA_EXCHANGE.md.
"""
from __future__ import annotations

import json
import math
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any

SCHEMA_VERSION = 1


class SchemaError(ValueError):
    """El JSON exportado no cumple el esquema esperado."""


@dataclass(frozen=True)
class Stack:
    """Ingrediente o producto con cantidad esperada por ciclo de crafteo."""
    type: str
    name: str
    amount: float
    ignored: float = 0.0  # cantidad no afectada por productividad (solo productos)

    @property
    def key(self) -> str:
        return self.name if self.type == "item" else f"{self.type}:{self.name}"


@dataclass(frozen=True)
class Machine:
    unit_number: int
    entity: str
    recipe: str
    energy: float            # segundos de crafteo base de la receta
    crafting_speed: float    # velocidad efectiva (incluye módulos/balizas)
    productivity_bonus: float
    status: str
    ingredients: tuple[Stack, ...]
    products: tuple[Stack, ...]
    missing: tuple[str, ...] | None = None   # ingredientes ausentes (solo si la máquina está parada por escasez); None = no exportado


@dataclass(frozen=True)
class ChestGroup:
    """Cofres de un mismo tipo de entidad (p. ej. 'iron-chest', 'logistic-chest-requester')."""
    name: str
    count: int
    slots: int
    empty_slots: int
    contents: dict[str, float]
    requests: dict[str, float]     # solo solicitantes/buffer: cantidad pedida por ítem


@dataclass(frozen=True)
class Inventories:
    tick: int
    groups: tuple[ChestGroup, ...]

    def total(self, item: str, *, where=lambda name: True) -> float:
        return sum(g.contents.get(item, 0.0) for g in self.groups if where(g.name))


@dataclass(frozen=True)
class Stats:
    """Contadores acumulados de las estadísticas de producción de Factorio.

    ``produced`` = input_counts y ``consumed`` = output_counts de LuaFlowStatistics
    (en Factorio "input" es lo que entra a la red, es decir, lo producido).
    """
    tick: int
    produced: dict[str, float]
    consumed: dict[str, float]


@dataclass(frozen=True)
class FactoryExport:
    schema_version: int
    game_version: str
    tick: int
    surface: str
    machines: tuple[Machine, ...]
    stats: Stats | None
    stats_prev: Stats | None
    skipped: dict[str, int] = field(default_factory=dict)
    inventories: Inventories | None = None
    inventories_prev: Inventories | None = None
    history: tuple[Stats, ...] = ()        # muestras periódicas de estadísticas acumuladas (más antigua primero)


def _num(d: dict, key: str, ctx: str, *, minimum: float | None = None, strict: bool = False) -> float:
    if key not in d:
        raise SchemaError(f"{ctx}: falta el campo '{key}'")
    v = d[key]
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v):
        raise SchemaError(f"{ctx}: '{key}' debe ser un número finito, recibido {v!r}")
    if minimum is not None and (v <= minimum if strict else v < minimum):
        raise SchemaError(f"{ctx}: '{key}'={v} fuera de rango (mínimo {'>' if strict else '>='} {minimum})")
    return float(v)


def _str(d: dict, key: str, ctx: str) -> str:
    v = d.get(key)
    if not isinstance(v, str) or not v:
        raise SchemaError(f"{ctx}: '{key}' debe ser una cadena no vacía")
    return v


def _as_dict(v: Any, ctx: str) -> dict:
    # table_to_json de Lua serializa una tabla vacía como [] en vez de {}
    if isinstance(v, list) and not v:
        return {}
    if not isinstance(v, dict):
        raise SchemaError(f"{ctx}: se esperaba un objeto")
    return v


def _as_list(v: Any, ctx: str) -> list:
    if isinstance(v, dict) and not v:
        return []
    if not isinstance(v, list):
        raise SchemaError(f"{ctx}: se esperaba una lista")
    return v


def _stack(d: dict, ctx: str) -> Stack:
    d = _as_dict(d, ctx)
    t = d.get("type", "item")
    return Stack(
        type=t if isinstance(t, str) else "item",
        name=_str(d, "name", ctx),
        amount=_num(d, "amount", ctx, minimum=0.0),
        ignored=_num(d, "ignored", ctx, minimum=0.0) if "ignored" in d else 0.0,
    )


def _machine(d: dict, i: int) -> Machine:
    ctx = f"machines[{i}]"
    d = _as_dict(d, ctx)
    status = d.get("status", "unknown")
    return Machine(
        unit_number=int(_num(d, "unit_number", ctx)),
        entity=_str(d, "entity", ctx),
        recipe=_str(d, "recipe", ctx),
        energy=_num(d, "energy", ctx, minimum=0.0, strict=True),
        crafting_speed=_num(d, "crafting_speed", ctx, minimum=0.0, strict=True),
        productivity_bonus=_num(d, "productivity_bonus", ctx, minimum=0.0),
        status=status if isinstance(status, str) else "unknown",
        ingredients=tuple(_stack(s, f"{ctx}.ingredients[{k}]") for k, s in enumerate(_as_list(d.get("ingredients", []), ctx))),
        products=tuple(_stack(s, f"{ctx}.products[{k}]") for k, s in enumerate(_as_list(d.get("products", []), ctx))),
        missing=(tuple(str(x) for x in _as_list(d["missing"], f"{ctx}.missing")) if "missing" in d else None),
    )


def _stats(d: Any, ctx: str) -> Stats | None:
    if d is None:
        return None
    d = _as_dict(d, ctx)
    out: dict[str, dict[str, float]] = {}
    for key in ("input_counts", "output_counts"):
        raw = _as_dict(d.get(key, {}), f"{ctx}.{key}")
        for name, v in raw.items():
            if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or v < 0:
                raise SchemaError(f"{ctx}.{key}[{name!r}] inválido: {v!r}")
        out[key] = {k: float(v) for k, v in raw.items()}
    return Stats(tick=int(_num(d, "tick", ctx, minimum=0.0)), produced=out["input_counts"], consumed=out["output_counts"])


def _counts(d: Any, ctx: str) -> dict[str, float]:
    raw = _as_dict(d, ctx)
    for name, v in raw.items():
        if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or v < 0:
            raise SchemaError(f"{ctx}[{name!r}] inválido: {v!r}")
    return {k: float(v) for k, v in raw.items()}


def _inventories(d: Any, ctx: str) -> Inventories | None:
    if d is None:
        return None
    d = _as_dict(d, ctx)
    groups = []
    for name, g in _as_dict(d.get("groups", {}), f"{ctx}.groups").items():
        gc = f"{ctx}.groups[{name!r}]"
        g = _as_dict(g, gc)
        groups.append(ChestGroup(
            name=name, count=int(_num(g, "count", gc, minimum=0.0)), slots=int(_num(g, "slots", gc, minimum=0.0)),
            empty_slots=int(_num(g, "empty_slots", gc, minimum=0.0)),
            contents=_counts(g.get("contents", {}), f"{gc}.contents"), requests=_counts(g.get("requests", {}), f"{gc}.requests")))
    return Inventories(tick=int(_num(d, "tick", ctx, minimum=0.0)), groups=tuple(sorted(groups, key=lambda g: g.name)))


def parse_export(data: Any) -> FactoryExport:
    """Valida y convierte el diccionario JSON en un :class:`FactoryExport`."""
    data = _as_dict(data, "raíz")
    ver = data.get("schema_version")
    if ver != SCHEMA_VERSION:
        raise SchemaError(f"schema_version={ver!r} no soportada (esperada {SCHEMA_VERSION})")
    machines = tuple(_machine(m, i) for i, m in enumerate(_as_list(data.get("machines", []), "machines")))
    if not machines:
        raise SchemaError("el export no contiene máquinas con receta")
    return FactoryExport(
        schema_version=ver,
        game_version=str(data.get("game_version", "unknown")),
        tick=int(_num(data, "tick", "raíz", minimum=0.0)),
        surface=_str(data, "surface", "raíz"),
        machines=machines,
        stats=_stats(data.get("stats"), "stats"),
        stats_prev=_stats(data.get("stats_prev"), "stats_prev"),
        skipped={k: int(v) for k, v in _as_dict(data.get("skipped", {}), "skipped").items()},
        inventories=_inventories(data.get("inventories"), "inventories"),
        inventories_prev=_inventories(data.get("inventories_prev"), "inventories_prev"),
        history=tuple(_stats(h, f"history[{i}]") for i, h in enumerate(_as_list(data.get("history", []), "history"))),
    )


def load_export(path: str | Path) -> FactoryExport:
    try:
        text = Path(path).read_text(encoding="utf-8")
        data = json.loads(text)
    except (OSError, json.JSONDecodeError) as exc:
        raise SchemaError(f"no se pudo leer {path}: {exc}") from exc
    return parse_export(data)


def with_previous(cur: FactoryExport, prev: FactoryExport) -> FactoryExport:
    """Empareja dos exports: usa las estadísticas de ``prev`` (más antiguo) como ``stats_prev`` de ``cur``.

    Sirve cuando el mod no pudo encadenar los snapshots (p. ej. se recargó una partida entre exports).
    """
    if cur.stats is None or prev.stats is None:
        raise SchemaError("ambos exports necesitan el bloque 'stats'")
    if prev.surface != cur.surface:
        raise SchemaError(f"superficies distintas: {prev.surface!r} vs {cur.surface!r}")
    if prev.stats.tick >= cur.stats.tick:
        raise SchemaError(f"el export previo (tick {prev.stats.tick}) debe ser ANTERIOR al actual (tick {cur.stats.tick}); "
                          "pasa primero el más reciente y en --prev el más antiguo")
    return replace(cur, stats_prev=prev.stats, inventories_prev=prev.inventories or cur.inventories_prev)
