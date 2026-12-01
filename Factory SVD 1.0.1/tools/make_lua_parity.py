"""Genera tests_lua/data_parity.lua: exports de prueba (JSON crudo) + el análisis de REFERENCIA calculado por el
motor Python (build_payload), para que el motor en Lua demuestre que reproduce los mismos resultados."""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
sys.path.insert(0, str(ROOT / "tools"))

from factorysvd.gui_payload import build_payload  # noqa: E402
from factorysvd.io_schema import load_export, parse_export, with_previous  # noqa: E402
from make_lua_testdata import lua  # noqa: E402

D = ROOT / "engine" / "tests" / "data"


def raw(name):
    return json.loads((D / name).read_text(encoding="utf-8"))


def main():
    real = raw("real_export_factorio_1_1.json")
    earlier = raw("real_export_factorio_1_1_earlier.json")
    real["stats_prev"] = earlier["stats"]                       # mismo emparejamiento que with_previous
    cases = [
        {"name": "sample", "raw": raw("sample_small_factory.json"),
         "specs": [{"mode": "max", "items": [["electronic-circuit", 1.0]], "avail": {}},
                   {"mode": "target", "items": [["electronic-circuit", 3.0]], "avail": {}}]},
        {"name": "scenario", "raw": raw("scenario_bottleneck.json"),
         "specs": [{"mode": "max", "items": [["electronic-circuit", 1.0]], "avail": {}},
                   {"mode": "target", "items": [["electronic-circuit", 3.0]], "avail": {}},
                   {"mode": "target", "items": [["electronic-circuit", 3.0]], "avail": {"copper-ore": 1.0}}]},
        {"name": "real", "raw": real,
         "specs": [{"mode": "max", "items": [["electronic-circuit", 1.0]], "avail": {"iron-ore": 24.07, "copper-ore": 3.4}},
                   {"mode": "target", "items": [["electronic-circuit", 2.0]], "avail": {"iron-ore": 24.07, "copper-ore": 3.4}},
                   {"mode": "target", "items": [["electronic-circuit", 10.0]], "avail": {"iron-ore": 24.07, "copper-ore": 3.4}},
                   {"mode": "target", "items": [["electronic-circuit", 40.0]], "avail": {}}]},
    ]
    for c in cases:
        exp = parse_export(json.loads(json.dumps(c["raw"])))
        base = build_payload(exp)
        c["expected"] = base
        c["expected_opt"] = []
        for sp in c["specs"]:
            items = {k: v for k, v in sp["items"]}
            pay = build_payload(exp, targets=items if sp["mode"] == "target" else None,
                                maximize=items if sp["mode"] == "max" else None, availability=sp["avail"] or None)
            c["expected_opt"].append(pay["opt"][0])
    out = ROOT / "tests_lua" / "data_parity.lua"
    out.write_text("-- GENERADO por tools/make_lua_parity.py (referencia: motor Python). No editar a mano.\nreturn " + lua(cases) + "\n", encoding="utf-8")
    print(f"{out.name}: {len(cases)} casos, {out.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main()
