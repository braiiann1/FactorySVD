"""Genera un export SINTÉTICO (no proviene del juego) con el formato del mod, para pruebas del motor.

Las tasas observadas se calculan aquí de forma independiente al motor (fórmulas directas).
Uso: python tools/make_sample.py  ->  engine/tests/data/sample_small_factory.json
"""
import json
from pathlib import Path

RECIPES = {  # nombre: (energía s, ingredientes, productos)
    "iron-plate": (3.2, [("iron-ore", 1)], [("iron-plate", 1)]),
    "copper-plate": (3.2, [("copper-ore", 1)], [("copper-plate", 1)]),
    "iron-gear-wheel": (0.5, [("iron-plate", 2)], [("iron-gear-wheel", 1)]),
    "copper-cable": (0.5, [("copper-plate", 1)], [("copper-cable", 2)]),
    "electronic-circuit": (0.5, [("iron-plate", 1), ("copper-cable", 3)], [("electronic-circuit", 1)]),
}
# receta, entidad, velocidad, nº máquinas, fracción trabajando, estado del resto
GROUPS = [
    ("iron-plate", "stone-furnace", 1.0, 8, 0.90, "item_ingredient_shortage"),
    ("iron-plate", "steel-furnace", 2.0, 4, 0.90, "item_ingredient_shortage"),
    ("copper-plate", "stone-furnace", 1.0, 6, 0.80, "item_ingredient_shortage"),
    ("iron-gear-wheel", "assembling-machine-2", 0.75, 2, 0.50, "full_output"),
    ("copper-cable", "assembling-machine-2", 0.75, 3, 0.70, "full_output"),
    ("electronic-circuit", "assembling-machine-2", 0.75, 4, 0.50, "item_ingredient_shortage"),
]
TICKS, T0 = 3600, 100000


def main() -> None:
    machines, uid = [], 1
    prod, cons = {}, {}
    for recipe, entity, speed, n, util, idle_status in GROUPS:
        energy, ing, pro = RECIPES[recipe]
        n_work = round(n * util)
        for k in range(n):
            machines.append({
                "unit_number": uid, "entity": entity, "recipe": recipe, "energy": energy,
                "crafting_speed": speed, "productivity_bonus": 0.0,
                "status": "working" if k < n_work else idle_status,
                "ingredients": [{"type": "item", "name": a, "amount": q} for a, q in ing],
                "products": [{"type": "item", "name": a, "amount": q, "ignored": 0} for a, q in pro],
            })
            uid += 1
        crafts_per_s = n_work * speed / energy  # observado: solo las máquinas en 'working'
        for a, q in ing:
            cons[a] = cons.get(a, 0.0) + q * crafts_per_s
        for a, q in pro:
            prod[a] = prod.get(a, 0.0) + q * crafts_per_s
    for ore in ("iron-ore", "copper-ore"):  # las minas no están en el modelo: producción ≈ consumo
        prod[ore] = cons[ore]
    names = sorted(set(prod) | set(cons))
    base = {n: 50000 for n in names}
    prev = {"tick": T0, "input_counts": dict(base), "output_counts": dict(base)}
    cur = {
        "tick": T0 + TICKS,
        "input_counts": {n: base[n] + round(prod.get(n, 0.0) * TICKS / 60) for n in names},
        "output_counts": {n: base[n] + round(cons.get(n, 0.0) * TICKS / 60) for n in names},
    }
    data = {"schema_version": 1, "source": "synthetic", "game_version": "2.0.x-sample", "tick": T0 + TICKS,
            "surface": "nauvis", "machines": machines, "stats": cur, "stats_prev": prev,
            "skipped": {"no_recipe": 0}}
    out = Path(__file__).resolve().parents[1] / "engine" / "tests" / "data" / "sample_small_factory.json"
    out.write_text(json.dumps(data, indent=1), encoding="utf-8")
    print(f"escrito {out} ({len(machines)} máquinas)")


if __name__ == "__main__":
    main()
