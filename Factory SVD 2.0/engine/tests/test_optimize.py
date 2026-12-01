import unittest
from pathlib import Path

import numpy as np

from factorysvd import svd as S
from factorysvd.io_schema import load_export
from factorysvd.matrices import build_model, capacity_bounds, classify_items, current_activity
from factorysvd.optimize import (machines_needed, physical_violations, solve_lsq,
                                 solve_max_throughput, solve_min_expansion)
from factorysvd.scaling import equilibrate

D = Path(__file__).parent / "data"


class TestSample(unittest.TestCase):
    """Fábrica sintética con solución analítica (ver cálculos en los comentarios)."""

    def setUp(self):
        self.m = build_model(load_export(D / "sample_small_factory.json"))

    def idx(self, recipe):
        return next(j for j, g in enumerate(self.m.processes) if g.recipe == recipe)

    def test_classification(self):
        k = classify_items(self.m)
        self.assertEqual(k["iron-ore"], "external")
        self.assertEqual(k["electronic-circuit"], "final")
        self.assertEqual(k["iron-plate"], "intermediate")

    def test_max_throughput_analytic(self):
        # cobre: 6 u.v. / 3.2 s = 1.875 plate/s -> 3.75 cable/s -> 1.25 circuit/s (el hierro sobra)
        p = solve_max_throughput(self.m, {"electronic-circuit": 1})
        self.assertEqual(p.status, "optimal")
        self.assertTrue(p.feasible)
        self.assertAlmostEqual(p.objective, 1.25, places=6)
        self.assertAlmostEqual(p.x[self.idx("copper-plate")], 6.0, places=6)  # a plena capacidad
        self.assertAlmostEqual(self.m.A[:, :] .dot(p.x)[self.m.item_index("electronic-circuit")], 1.25, places=6)
        names = [(t, n) for t, n, _ in p.binding]
        self.assertIn(("capacidad", "copper-plate"), names)
        # precio sombra de capacidad: +1 u.v. de cobre = 0.3125 plate/s -> 0.625 cable/s -> 0.2083 circuit/s
        price = next(v for t, n, v in p.binding if t == "capacidad" and n == "copper-plate")
        self.assertAlmostEqual(price, 0.3125 * 2 / 3, places=6)

    def test_availability_limits_throughput(self):
        # 1 mineral de cobre/s -> 1 plate/s -> 2 cable/s -> 2/3 circuit/s
        p = solve_max_throughput(self.m, {"electronic-circuit": 1}, availability={"copper-ore": 1.0})
        self.assertAlmostEqual(p.objective, 2 / 3, places=6)
        self.assertTrue(p.feasible)

    def test_min_expansion_analytic(self):
        # 3 circuit/s -> 9 cable/s -> 4.5 plate/s de cobre = 14.4 u.v.; capacidad 6 => faltan 8.4 u.v. = 9 hornos v=1
        p = solve_min_expansion(self.m, {"electronic-circuit": 3.0})
        self.assertEqual(p.status, "optimal")
        self.assertTrue(p.feasible)
        self.assertAlmostEqual(p.objective, 8.4, places=6)
        need = machines_needed(self.m, p.extra)
        self.assertEqual(len(need), 1)
        self.assertEqual((need[0][0], need[0][2]), ("copper-plate", 9))
        # el resto de procesos no requiere ampliación (hierro: 9.6 de 16 u.v.; cable: 2.25 de 2.25)
        self.assertAlmostEqual(p.x[self.idx("iron-plate")], 9.6, places=6)

    def test_no_expansion_needed(self):
        p = solve_min_expansion(self.m, {"electronic-circuit": 0.5})
        self.assertAlmostEqual(p.objective, 0.0, places=9)
        self.assertEqual(machines_needed(self.m, p.extra), [])

    def test_infeasible_never_reported_feasible(self):
        p = solve_min_expansion(self.m, {"iron-ore": 5.0})   # nadie produce mineral
        self.assertEqual(p.status, "infeasible")
        self.assertFalse(p.feasible)
        p = solve_min_expansion(self.m, {"electronic-circuit": 3.0}, availability={"copper-ore": 1.0})
        self.assertEqual(p.status, "infeasible")             # con 1 mineral/s no hay 3 circuitos/s

    def test_input_validation(self):
        with self.assertRaises(KeyError):
            solve_min_expansion(self.m, {"nope": 1.0})
        with self.assertRaises(ValueError):
            solve_min_expansion(self.m, {})
        with self.assertRaises(ValueError):
            solve_max_throughput(self.m, {"electronic-circuit": -1})

    def test_lsq_bounds_and_residual(self):
        cap = self.m.capacity
        b_ok = self.m.A @ (0.5 * cap)
        p = solve_lsq(self.m, b_ok)
        np.testing.assert_allclose(p.x, 0.5 * cap, atol=1e-8)
        self.assertAlmostEqual(p.objective, 0.0, places=8)
        p2 = solve_lsq(self.m, self.m.A @ (2.0 * cap))       # exige el doble de la capacidad
        self.assertTrue(np.all(p2.x <= cap + 1e-9) and np.all(p2.x >= -1e-12))
        self.assertGreater(p2.objective, 1e-3)               # no es alcanzable: residuo > 0

    def test_pinv_solution_can_be_physically_infeasible(self):
        res = S.svd_analysis(self.m.A)
        x = S.solve_min_norm(res, self.m.A @ (2.0 * self.m.capacity))  # consistente, pero exige 2× capacidad
        v = physical_violations(self.m, x)
        self.assertEqual(v["sobre_capacidad"], 5)
        self.assertAlmostEqual(v["peor_exceso_rel"], 1.0, places=6)

    def test_current_activity_from_status(self):
        x = current_activity(self.m)
        # circuitos: 4 máquinas v0.75, 2 trabajando -> 1.5 u.v.
        self.assertAlmostEqual(x[self.idx("electronic-circuit")], 1.5)


class TestScaling(unittest.TestCase):
    def test_equilibrate_properties(self):
        m = build_model(load_export(D / "real_export_factorio_1_1.json"))
        sc = equilibrate(m)
        self.assertLessEqual(np.max(np.abs(sc.As)), 1 + 1e-12)
        np.testing.assert_allclose(np.max(np.abs(sc.As), axis=1), 1.0)
        u = np.full(len(m.processes), 0.3)
        np.testing.assert_allclose(sc.u_from_x(sc.x_from_u(u)), u)
        # el escalado no cambia el rango, pero sí baja mucho el condicionamiento aparente
        r0, r1 = S.svd_analysis(m.A), S.svd_analysis(sc.As)
        self.assertEqual(r0.rank, r1.rank)
        self.assertLess(r1.cond_effective, r0.cond_effective)


class TestRealFactory(unittest.TestCase):
    def setUp(self):
        self.m = build_model(load_export(D / "real_export_factorio_1_1.json"))

    def test_max_throughput_is_verified_feasible(self):
        p = solve_max_throughput(self.m, {"electronic-circuit": 1})
        self.assertEqual(p.status, "optimal")
        self.assertTrue(p.feasible)
        self.assertLessEqual(p.max_violation, 1e-6)
        pos, _ = capacity_bounds(self.m)
        i = self.m.item_index("electronic-circuit")
        self.assertLessEqual(p.objective, pos[i] + 1e-6)     # nunca más que la capacidad de placa
        self.assertGreater(p.objective, 0)

    def test_expansion_grows_with_target(self):
        a = solve_min_expansion(self.m, {"electronic-circuit": 10.0})
        b = solve_min_expansion(self.m, {"electronic-circuit": 40.0})
        self.assertTrue(a.feasible and b.feasible)
        self.assertLessEqual(a.objective, b.objective + 1e-9)
        self.assertGreater(b.objective, 0)



class TestExperimentsSmoke(unittest.TestCase):
    def test_run_all_writes_outputs(self):
        import tempfile
        from factorysvd.experiments import run_all
        with tempfile.TemporaryDirectory() as d:
            text = run_all(str(D / "sample_small_factory.json"), d)
            for f in ("results.md", "e1_low_rank.png", "e2_truncation.png", "e3_conditioning.png", "e5_performance.png", "e4_pinv_vs_bounded.csv"):
                self.assertTrue((Path(d) / f).exists(), f)
            self.assertIn("E3", text)



class TestPairedRealExports(unittest.TestCase):
    """Dos exports reales (ventana de 1411 ticks); el mod no encadenó stats_prev, así que se emparejan."""
    def setUp(self):
        from factorysvd.io_schema import SchemaError, with_previous
        self.SchemaError = SchemaError
        self.later = load_export(D / "real_export_factorio_1_1.json")
        self.earlier = load_export(D / "real_export_factorio_1_1_earlier.json")
        self.paired = with_previous(self.later, self.earlier)

    def test_observed_rates_and_conservation(self):
        from factorysvd.matrices import observed_rates
        obs = observed_rates(self.paired)
        self.assertIsNotNone(obs)
        # recetas 1:1 → lo producido de placa = lo consumido de mineral (valida exportador y convención input/output)
        self.assertAlmostEqual(obs["iron-plate"][0], obs["iron-ore"][1], places=6)
        self.assertAlmostEqual(obs["copper-plate"][0], obs["copper-ore"][1], places=6)
        self.assertAlmostEqual(obs["iron-plate"][0], 24.281, places=2)

    def test_order_is_checked(self):
        from factorysvd.io_schema import with_previous
        with self.assertRaisesRegex(self.SchemaError, "ANTERIOR"):
            with_previous(self.earlier, self.later)

    def test_cli_prev(self):
        import contextlib, io
        from factorysvd.cli import main
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = main(["analyze", str(D / "real_export_factorio_1_1.json"), "--prev", str(D / "real_export_factorio_1_1_earlier.json")])
        self.assertEqual(rc, 0)
        self.assertIn("Ventana de observación: 23.5 s", buf.getvalue())
        self.assertIn("ventana corta", buf.getvalue())



class TestNoSpuriousActivity(unittest.TestCase):
    """Regresión: el LP degenerado recomendaba subir procesos irrelevantes (stone-brick, sulfur, ...)."""
    def test_real_factory_only_needed_processes(self):
        m = build_model(load_export(D / "real_export_factorio_1_1.json"))
        p = solve_max_throughput(m, {"electronic-circuit": 1}, availability={"iron-ore": 24.07, "copper-ore": 3.40})
        self.assertTrue(p.feasible)
        active = {g.recipe for g, x in zip(m.processes, p.x) if x > 1e-6}
        for irrelevant in ("stone-brick", "sulfur", "lubricant", "advanced-oil-processing", "steel-plate", "advanced-circuit"):
            self.assertNotIn(irrelevant, active)
        self.assertIn("electronic-circuit", active)

    def test_expansion_minimal_activity(self):
        m = build_model(load_export(D / "real_export_factorio_1_1.json"))
        q = solve_min_expansion(m, {"electronic-circuit": 10.0})
        self.assertTrue(q.feasible)
        active = {g.recipe for g, x in zip(m.processes, q.x) if x > 1e-6}
        self.assertNotIn("stone-brick", active)
        self.assertNotIn("sulfur", active)


if __name__ == "__main__":
    unittest.main()
