"""Construcción de la matriz de producción/consumo A ∈ R^(m×n).

Convención:
  * filas    = ítems/fluidos (m)
  * columnas = procesos (n): receta × bonus de productividad
  * A[i, j]  = unidades/segundo del ítem i por UNA unidad de velocidad de crafteo del proceso j
               (una máquina de velocidad v aporta v unidades). Producción > 0, consumo < 0.
  * x_j      = unidades de velocidad activas del proceso j (0 ≤ x_j ≤ capacity_j = Σ velocidades).
Así, (A @ x)[i] es el balance neto del ítem i en ud/s.
"""
from __future__ import annotations

from collections import Counter, defaultdict
from dataclasses import dataclass

import numpy as np

from .io_schema import FactoryExport, Machine, Stack


@dataclass(frozen=True)
class ProcessGroup:
    """Un proceso = receta × bonus de productividad.

    Máquinas de distinto tipo/velocidad que ejecutan la misma receta dan columnas exactamente
    proporcionales; se fusionan en una sola y la velocidad pasa a ser capacidad:
    ``capacity`` = Σ crafting_speed de sus máquinas (unidades de velocidad).
    """
    recipe: str
    productivity_bonus: float
    energy: float
    ingredients: tuple[Stack, ...]
    products: tuple[Stack, ...]
    n_machines: int
    capacity: float
    entities: dict[str, int]       # tipo de máquina -> cantidad
    status_counts: dict[str, int]
    working_capacity: float        # Σ velocidades de las máquinas en estado "working" (foto instantánea)
    status_capacity: dict[str, float]            # estado -> Σ velocidades de las máquinas en ese estado
    missing_capacity: dict[str, float] | None    # ítem -> Σ velocidades de máquinas a las que les falta (None = no exportado)
    max_speed: float               # velocidad de la máquina más rápida del grupo (referencia para "nº de máquinas")

    @property
    def label(self) -> str:
        return self.recipe if self.productivity_bonus == 0 else f"{self.recipe} (prod +{self.productivity_bonus:g})"

    @property
    def n_working(self) -> int:
        return self.status_counts.get("working", 0)


@dataclass(frozen=True)
class FactoryModel:
    items: tuple[str, ...]
    processes: tuple[ProcessGroup, ...]
    A: np.ndarray            # (m, n): ud/s por unidad de velocidad de crafteo
    capacity: np.ndarray     # (n,) unidades de velocidad disponibles por proceso

    def item_index(self, name: str) -> int:
        return self.items.index(name)


def _by_status(ms: list[Machine]) -> dict[str, float]:
    out: dict[str, float] = defaultdict(float)
    for m in ms:
        out[m.status] += m.crafting_speed
    return dict(out)


def _missing_capacity(ms: list[Machine]) -> dict[str, float] | None:
    """None si el export no trae 'missing' en ninguna máquina parada por escasez (mod antiguo)."""
    shortage = [m for m in ms if m.status in SHORTAGE_STATUSES]
    if shortage and all(m.missing is None for m in shortage):
        return None
    out: dict[str, float] = defaultdict(float)
    for m in shortage:
        for k in (m.missing or ()):
            out[k] += m.crafting_speed
    return dict(out)


SHORTAGE_STATUSES = frozenset({"item_ingredient_shortage", "fluid_ingredient_shortage", "no_ingredients"})
BLOCKED_STATUSES = frozenset({"full_output"})
ENERGY_STATUSES = frozenset({"no_power", "low_power", "no_fuel"})


def group_machines(machines: tuple[Machine, ...]) -> list[ProcessGroup]:
    """Agrupa las máquinas por (receta, productividad)."""
    buckets: dict[tuple, list[Machine]] = defaultdict(list)
    for m in machines:
        buckets[(m.recipe, round(m.productivity_bonus, 6))].append(m)
    groups = []
    for key in sorted(buckets):
        ms = buckets[key]
        first = ms[0]
        groups.append(ProcessGroup(
            recipe=first.recipe, productivity_bonus=first.productivity_bonus,
            energy=first.energy, ingredients=first.ingredients, products=first.products,
            n_machines=len(ms), capacity=float(sum(m.crafting_speed for m in ms)),
            entities=dict(Counter(m.entity for m in ms)),
            status_counts=dict(Counter(m.status for m in ms)),
            working_capacity=float(sum(m.crafting_speed for m in ms if m.status == "working")),
            status_capacity=_by_status(ms),
            missing_capacity=_missing_capacity(ms),
            max_speed=float(max(m.crafting_speed for m in ms)),
        ))
    return groups


def build_model(export: FactoryExport) -> FactoryModel:
    groups = group_machines(export.machines)
    items = sorted({s.key for g in groups for s in (*g.ingredients, *g.products)})
    index = {name: i for i, name in enumerate(items)}
    A = np.zeros((len(items), len(groups)))
    for j, g in enumerate(groups):
        crafts_per_s = 1.0 / g.energy  # ciclos/s por unidad de velocidad de crafteo
        for s in g.ingredients:
            A[index[s.key], j] -= s.amount * crafts_per_s
        for s in g.products:
            # productividad: solo la parte no ignorada se multiplica por (1 + bonus)
            eff = s.amount + max(0.0, s.amount - s.ignored) * g.productivity_bonus
            A[index[s.key], j] += eff * crafts_per_s
    capacity = np.array([g.capacity for g in groups], dtype=float)
    return FactoryModel(tuple(items), tuple(groups), A, capacity)


def classify_items(model: FactoryModel) -> dict[str, str]:
    """'external' (nadie lo produce en el modelo), 'final' (nadie lo consume) o 'intermediate'."""
    pos, neg = capacity_bounds(model)
    kinds = {}
    for i, name in enumerate(model.items):
        if pos[i] <= 0 < neg[i]:
            kinds[name] = "external"
        elif neg[i] <= 0 < pos[i]:
            kinds[name] = "final"
        else:
            kinds[name] = "intermediate"
    return kinds


def current_activity(model: FactoryModel) -> np.ndarray:
    """Actividad actual estimada x_j (unidades de velocidad) = capacidad de máquinas 'working'.

    Es una FOTO del instante del export, no un promedio: las máquinas alternan estados.
    """
    return np.array([g.working_capacity for g in model.processes], dtype=float)


def capacity_bounds(model: FactoryModel) -> tuple[np.ndarray, np.ndarray]:
    """Producción y consumo máximos teóricos de cada ítem (ud/s) con todas las máquinas al 100 %."""
    pos = np.clip(model.A, 0, None) @ model.capacity
    neg = np.clip(-model.A, 0, None) @ model.capacity
    return pos, neg


def observed_rates(export: FactoryExport) -> dict[str, tuple[float, float]] | None:
    """Tasas observadas (producido, consumido) en ud/s a partir de dos snapshots acumulados.

    Devuelve None si no hay dos snapshots válidos (primer export o contadores reiniciados).
    """
    cur, prev = export.stats, export.stats_prev
    if cur is None or prev is None or cur.tick <= prev.tick:
        return None
    dt = (cur.tick - prev.tick) / 60.0
    rates: dict[str, tuple[float, float]] = {}
    for name in set(cur.produced) | set(cur.consumed) | set(prev.produced) | set(prev.consumed):
        dp = cur.produced.get(name, 0.0) - prev.produced.get(name, 0.0)
        dc = cur.consumed.get(name, 0.0) - prev.consumed.get(name, 0.0)
        if dp < 0 or dc < 0:
            return None
        rates[name] = (dp / dt, dc / dt)
    return rates
