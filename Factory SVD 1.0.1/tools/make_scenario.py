"""Escenario SINTÉTICO con respuesta conocida para probar el diagnóstico (formato del mod v0.2).

Historia: el cobre está saturado (6 hornos trabajando) y no alcanza para el cable; el cable falta a los circuitos
(cascada). Los engranajes tienen la salida llena (producto final no retirado) y las barras de hierro no tienen energía.
Cofres: un solicitante de circuitos sin stock disponible, otro de placas de hierro con stock en el almacén,
y un grupo de cofres de hierro casi lleno. Por defecto el régimen es constante; build(factors) permite generar variantes (p. ej. eficiencia decreciente).
"""
import json
from pathlib import Path

RECIPES = {
    "iron-plate": (3.2, [("iron-ore", 1)], [("iron-plate", 1)]),
    "copper-plate": (3.2, [("copper-ore", 1)], [("copper-plate", 1)]),
    "iron-gear-wheel": (0.5, [("iron-plate", 2)], [("iron-gear-wheel", 1)]),
    "copper-cable": (0.5, [("copper-plate", 1)], [("copper-cable", 2)]),
    "electronic-circuit": (0.5, [("iron-plate", 1), ("copper-cable", 3)], [("electronic-circuit", 1)]),
    "iron-stick": (0.5, [("iron-plate", 1)], [("iron-stick", 2)]),
}
# receta, entidad, velocidad, [(estado, nº, faltantes)]
GROUPS = [
    ("iron-plate", "stone-furnace", 1.0, [("working", 8, None)]),
    ("copper-plate", "stone-furnace", 1.0, [("working", 6, None)]),
    ("copper-cable", "assembling-machine-2", 0.75, [("working", 1, None), ("item_ingredient_shortage", 2, ["copper-plate"])]),
    ("electronic-circuit", "assembling-machine-2", 0.75, [("working", 1, None), ("item_ingredient_shortage", 3, ["copper-cable"])]),
    ("iron-gear-wheel", "assembling-machine-2", 0.75, [("full_output", 2, None)]),
    ("iron-stick", "assembling-machine-1", 0.5, [("no_power", 2, None)]),
]
T0, STEP = 100000, 1800                       # 6 intervalos de 30 s
CONSTANT = [1.0] * 6


def build(factors=None) -> dict:
    FACTORS = factors or CONSTANT
    machines, uid = [], 1
    prod, cons = {}, {}                      # ud/s a plena marcha de lo que realmente trabaja
    for recipe, entity, speed, states in GROUPS:
        energy, ing, pro = RECIPES[recipe]
        for status, n, missing in states:
            for _ in range(n):
                m = {"unit_number": uid, "entity": entity, "recipe": recipe, "energy": energy, "crafting_speed": speed,
                     "productivity_bonus": 0.0, "status": status,
                     "ingredients": [{"type": "item", "name": a, "amount": q} for a, q in ing],
                     "products": [{"type": "item", "name": a, "amount": q, "ignored": 0} for a, q in pro]}
                if missing is not None:
                    m["missing"] = missing
                machines.append(m); uid += 1
            if status == "working":
                crafts = n * speed / energy
                for a, q in ing: cons[a] = cons.get(a, 0.0) + q * crafts
                for a, q in pro: prod[a] = prod.get(a, 0.0) + q * crafts
    for ore in ("iron-ore", "copper-ore"):
        prod[ore] = cons.get(ore, 0.0)
    names = sorted(set(prod) | set(cons))

    def snap(k):  # contadores acumulados tras k intervalos
        tp = {n: 50000 for n in names}; tc = {n: 50000 for n in names}
        for f in FACTORS[:k]:
            for n in names:
                tp[n] += prod.get(n, 0.0) * f * STEP / 60; tc[n] += cons.get(n, 0.0) * f * STEP / 60
        return {"tick": T0 + k * STEP, "input_counts": {n: round(v) for n, v in tp.items()},
                "output_counts": {n: round(v) for n, v in tc.items()}}

    inv = {"tick": T0 + 6 * STEP, "groups": {
        "iron-chest": {"count": 10, "slots": 320, "empty_slots": 8, "contents": {"iron-plate": 4000, "iron-gear-wheel": 1200}, "requests": {}},
        "logistic-chest-storage": {"count": 2, "slots": 96, "empty_slots": 40, "contents": {"iron-plate": 3000}, "requests": {}},
        "logistic-chest-passive-provider": {"count": 1, "slots": 48, "empty_slots": 40, "contents": {"iron-gear-wheel": 500}, "requests": {}},
        "logistic-chest-requester": {"count": 2, "slots": 96, "empty_slots": 80, "contents": {"electronic-circuit": 50, "iron-plate": 100},
                                      "requests": {"electronic-circuit": 200, "iron-plate": 400}}}}
    return {"schema_version": 1, "source": "synthetic-scenario", "game_version": "1.1", "tick": T0 + 6 * STEP, "surface": "nauvis",
            "machines": machines, "stats": snap(6), "stats_prev": snap(4), "skipped": {"no_recipe": 0},
            "inventories": inv, "history": [snap(k) for k in range(0, 6)]}


if __name__ == "__main__":
    out = Path(__file__).resolve().parents[1] / "engine" / "tests" / "data" / "scenario_bottleneck.json"
    out.write_text(json.dumps(build(), indent=1), encoding="utf-8")
    print("escrito", out)
