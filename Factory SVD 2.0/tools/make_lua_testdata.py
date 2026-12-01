"""Genera datos de referencia (NumPy/SciPy) como un fichero Lua para probar el núcleo numérico en Lua.

Captura también los LP y mínimos cuadrados REALES que resuelve el motor Python con las fábricas de prueba
(parcheando linprog/lsq_linear), de modo que Lua deba reproducir exactamente esos problemas.
"""
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))

from factorysvd import observed as obs_mod, optimize as opt_mod, svd as S  # noqa: E402
from factorysvd.io_schema import load_export, with_previous  # noqa: E402
from factorysvd.matrices import build_model, observed_rates  # noqa: E402
from factorysvd.scaling import equilibrate  # noqa: E402
from scipy.optimize import linprog as real_linprog, lsq_linear as real_lsq  # noqa: E402

D = ROOT / "engine" / "tests" / "data"


def lua(v, ind=0):
    pad = "  " * ind
    if isinstance(v, (bool, np.bool_)):
        return "true" if v else "false"
    if isinstance(v, (int, np.integer)):
        return str(int(v))
    if isinstance(v, (float, np.floating)):
        if np.isinf(v):
            return "math.huge" if v > 0 else "-math.huge"
        return repr(float(v))
    if isinstance(v, str):
        return '"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"'
    if v is None:
        return "nil"
    if isinstance(v, np.ndarray):
        v = v.tolist()
    if isinstance(v, (list, tuple)):
        if all(isinstance(x, (int, float, np.floating, np.integer)) and not isinstance(x, bool) for x in v):
            return "{" + ",".join(lua(x) for x in v) + "}"
        return "{\n" + ",\n".join(pad + "  " + lua(x, ind + 1) for x in v) + "\n" + pad + "}"
    if isinstance(v, dict):
        return "{\n" + ",\n".join(f'{pad}  [{lua(k)}] = {lua(x, ind + 1)}' for k, x in v.items()) + "\n" + pad + "}"
    raise TypeError(type(v))


def svd_case(name, A):
    res = S.svd_analysis(A)
    return {"name": name, "m": A.shape[0], "n": A.shape[1], "A": A, "S": res.S, "rank": res.rank,
            "cond_eff": res.cond_effective}


def with_bounds_as_rows(c, A_ub, b_ub, bounds):
    """Convierte cotas superiores de variable en filas, como hará el constructor de LP en Lua."""
    A, b = [list(r) for r in A_ub], list(b_ub)
    n = len(c)
    for j, (lo, hi) in enumerate(bounds):
        assert lo == 0 or lo is None
        if hi is not None and np.isfinite(hi):
            row = [0.0] * n
            row[j] = 1.0
            A.append(row); b.append(float(hi))
    return A, b


def main():
    rng = np.random.default_rng(7)
    cases = {"svd": [], "lp": [], "bvls": []}
    # ---- SVD
    for fname in ("sample_small_factory", "scenario_bottleneck", "real_export_factorio_1_1"):
        m = build_model(load_export(D / f"{fname}.json"))
        cases["svd"].append(svd_case(f"{fname}:A", m.A))
        cases["svd"].append(svd_case(f"{fname}:As", equilibrate(m).As))
    B = rng.standard_normal((12, 5)) @ rng.standard_normal((5, 9))          # 12x9, rango 5
    cases["svd"].append(svd_case("rank5_12x9", B))
    cases["svd"].append(svd_case("wide_4x10", rng.standard_normal((4, 10))))
    cases["svd"].append(svd_case("tall_30x3", rng.standard_normal((30, 3))))
    Q1, _ = np.linalg.qr(rng.standard_normal((20, 20))); Q2, _ = np.linalg.qr(rng.standard_normal((20, 20)))
    cases["svd"].append(svd_case("illcond_1e10", (Q1 * np.logspace(0, -10, 20)) @ Q2.T))
    cases["svd"].append(svd_case("single_col", np.array([[3.0], [4.0]])))
    # ---- LP aleatorios
    for k in range(12):
        n, m = int(rng.integers(4, 14)), int(rng.integers(5, 16))
        A = rng.standard_normal((m, n)) * (rng.random((m, n)) < 0.6)
        x0 = rng.random(n) * 3
        b = A @ x0 + rng.uniform(-0.5, 2.0, m)          # algunas filas obligan a x ≥ algo (b negativo)
        c = rng.standard_normal(n)
        bounds = [(0, 6.0)] * n
        Af, bf = with_bounds_as_rows(c, A, b, bounds)
        r = real_linprog(c, A_ub=A, b_ub=b, bounds=bounds, method="highs")
        cases["lp"].append({"name": f"rand{k}", "c": c, "A": Af, "b": bf, "status": {0: "optimal", 2: "infeasible", 3: "unbounded"}.get(r.status, "other"),
                            "objective": float(r.fun) if r.status == 0 else None})
    # ---- LP y LS reales capturados del motor
    captured_lp, captured_ls = [], []

    def spy_linprog(c, A_ub=None, b_ub=None, bounds=None, method=None, **kw):
        r = real_linprog(c, A_ub=A_ub, b_ub=b_ub, bounds=bounds, method=method, **kw)
        if r.status == 0 and A_ub is not None:
            bnds = bounds if isinstance(bounds, list) else [bounds] * len(c)
            norm = [(0, (hi if hi is not None else np.inf)) for _, hi in bnds]
            Af, bf = with_bounds_as_rows(c, A_ub, b_ub, norm)
            captured_lp.append({"c": list(c), "A": Af, "b": bf, "objective": float(r.fun), "status": "optimal"})
        return r

    def spy_lsq(A, b, bounds=None, method=None, **kw):
        r = real_lsq(A, b, bounds=bounds, method=method, **kw)
        captured_ls.append({"M": A, "y": b, "ub": np.asarray(bounds[1], float), "x": np.clip(r.x, 0, bounds[1]), "cost": float(r.cost)})
        return r

    opt_mod.linprog, obs_mod.lsq_linear = spy_linprog, spy_lsq
    for fname, avail in (("sample_small_factory", {}), ("scenario_bottleneck", {}), ("real_export_factorio_1_1", {"iron-ore": 24.07, "copper-ore": 3.4})):
        e = load_export(D / f"{fname}.json")
        if fname.startswith("real"):
            e = with_previous(e, load_export(D / "real_export_factorio_1_1_earlier.json"))   # dos exports reales
        m = build_model(e)
        for item in ("electronic-circuit",):
            if item in m.items:
                opt_mod.solve_max_throughput(m, {item: 1.0}, avail or None)
                opt_mod.solve_min_expansion(m, {item: 3.0 if fname != "real_export_factorio_1_1" else 2.0}, avail or None)
        rates = observed_rates(e)
        if rates:
            obs_mod.estimate_activity(m, rates)
    for i, case in enumerate(captured_lp):
        case["name"] = f"captured_lp{i}"
        cases["lp"].append(case)
    for i, case in enumerate(captured_ls):
        case["name"] = f"captured_ls{i}"
        cases["bvls"].append(case)
    out = ROOT / "tests_lua" / "data_numeric.lua"
    out.write_text("-- GENERADO por tools/make_lua_testdata.py (NumPy/SciPy). No editar a mano.\nreturn " + lua(cases) + "\n", encoding="utf-8")
    print(f"{out.name}: {len(cases['svd'])} SVD, {len(cases['lp'])} LP, {len(cases['bvls'])} LS; {out.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main()
