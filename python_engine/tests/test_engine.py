import copy
import json
import unittest
from pathlib import Path

import numpy as np

from factorysvd import svd as S
from factorysvd.io_schema import SchemaError, load_export, parse_export
from factorysvd.matrices import build_model, capacity_bounds, observed_rates
from factorysvd.report import analyze

DATA = Path(__file__).parent / "data" / "sample_small_factory.json"


def raw():
    return json.loads(DATA.read_text(encoding="utf-8"))


def mini_export(recipes):
    """Export mínimo: recipes = {nombre: (ingredientes, productos)}, una máquina v=1, energía 1 s por receta."""
    machines = []
    for i, (name, (ing, pro)) in enumerate(recipes.items(), 1):
        machines.append({
            "unit_number": i, "entity": "assembling-machine-1", "recipe": name, "energy": 1.0,
            "crafting_speed": 1.0, "productivity_bonus": 0.0, "status": "working",
            "ingredients": [{"type": "item", "name": a, "amount": q} for a, q in ing],
            "products": [{"type": "item", "name": a, "amount": q, "ignored": 0} for a, q in pro]})
    return parse_export({"schema_version": 1, "tick": 1, "surface": "nauvis", "machines": machines})


class TestMatrix(unittest.TestCase):
    def setUp(self):
        self.export = load_export(DATA)
        self.model = build_model(self.export)

    def col(self, label_prefix):
        j = next(j for j, g in enumerate(self.model.processes) if g.label.startswith(label_prefix))
        return j

    def test_shape_and_capacity(self):
        # una columna por receta; la capacidad es Σ velocidades de sus máquinas
        self.assertEqual(self.model.A.shape, (7, 5))
        self.assertEqual(sum(g.n_machines for g in self.model.processes), 27)
        self.assertAlmostEqual(self.model.capacity[self.col("iron-plate")], 8 * 1.0 + 4 * 2.0)
        self.assertAlmostEqual(self.model.capacity[self.col("copper-cable")], 3 * 0.75)
        self.assertEqual(self.model.processes[self.col("iron-plate")].entities, {"stone-furnace": 8, "steel-furnace": 4})

    def test_coefficients_hand_computed(self):
        # hierro: 1 mineral / 3.2 s -> 1 placa / 3.2 s por unidad de velocidad
        j = self.col("iron-plate")
        A, m = self.model.A, self.model
        self.assertAlmostEqual(A[m.item_index("iron-ore"), j], -1 / 3.2)
        self.assertAlmostEqual(A[m.item_index("iron-plate"), j], 1 / 3.2)
        # cable: 1 cobre / 0.5 s -> 2 cables; 2 ciclos/s por unidad de velocidad
        j = self.col("copper-cable")
        self.assertAlmostEqual(A[m.item_index("copper-plate"), j], -2.0)
        self.assertAlmostEqual(A[m.item_index("copper-cable"), j], 4.0)
        # circuito: 1 hierro + 3 cable por ciclo
        j = self.col("electronic-circuit")
        self.assertAlmostEqual(A[m.item_index("copper-cable"), j], -6.0)
        self.assertAlmostEqual(A[m.item_index("electronic-circuit"), j], 2.0)

    def test_productivity_only_on_non_ignored_amount(self):
        d = raw()
        d["machines"] = [m for m in d["machines"] if m["recipe"] == "iron-plate" and m["entity"] == "stone-furnace"][:1]
        self.assertEqual(len(d["machines"]), 1)
        d["machines"][0]["productivity_bonus"] = 0.5
        model = build_model(parse_export(d))
        self.assertAlmostEqual(model.A[model.item_index("iron-plate"), 0], 1.5 / 3.2)
        d["machines"][0]["products"][0]["ignored"] = 1  # catalizador: nada se multiplica
        model = build_model(parse_export(d))
        self.assertAlmostEqual(model.A[model.item_index("iron-plate"), 0], 1 / 3.2)

    def test_capacity_bounds_and_observed(self):
        pos, neg = capacity_bounds(self.model)
        i = self.model.item_index("electronic-circuit")
        self.assertAlmostEqual(pos[i], 4 * 1.5)  # 4 máquinas × v0.75 → 3 unidades × 2 ud/s
        obs = observed_rates(self.export)
        self.assertAlmostEqual(obs["electronic-circuit"][0], 2 * 1.5, places=3)  # 2 máquinas working

    def test_observed_none_without_two_snapshots(self):
        d = raw()
        d["stats_prev"] = None
        self.assertIsNone(observed_rates(parse_export(d)))


class TestSVD(unittest.TestCase):
    def setUp(self):
        self.A = build_model(load_export(DATA)).A
        self.res = S.svd_analysis(self.A)

    def test_reconstruction(self):
        m, n = self.A.shape
        Sig = np.zeros((m, n))
        np.fill_diagonal(Sig, self.res.S)
        np.testing.assert_allclose(self.res.U @ Sig @ self.res.Vt, self.A, atol=1e-12)

    def test_orthogonality(self):
        np.testing.assert_allclose(self.res.U.T @ self.res.U, np.eye(7), atol=1e-12)
        np.testing.assert_allclose(self.res.Vt @ self.res.Vt.T, np.eye(5), atol=1e-12)

    def test_full_column_rank(self):
        self.assertEqual(self.res.rank, 5)
        self.assertEqual(np.linalg.matrix_rank(self.A), 5)
        self.assertEqual(S.null_space(self.res).shape, (5, 0))
        self.assertFalse(self.res.is_rank_deficient)
        self.assertTrue(np.isfinite(self.res.cond_2))
        self.assertAlmostEqual(self.res.cond_2, np.linalg.cond(self.A), places=8)

    def test_alternative_route_is_detected(self):
        # Z (a→c) = X (a→b) + Y (b→c): ruta alternativa => dependencia lineal real
        exp = mini_export({"X": ([("a", 1)], [("b", 1)]), "Y": ([("b", 1)], [("c", 1)]), "Z": ([("a", 1)], [("c", 1)])})
        model = build_model(exp)
        res = S.svd_analysis(model.A)
        self.assertEqual(res.rank, 2)
        N = S.null_space(res)
        self.assertEqual(N.shape, (3, 1))
        np.testing.assert_allclose(model.A @ N, 0, atol=1e-12)
        v = N[:, 0] / N[0, 0]  # columnas ordenadas: X, Y, Z
        np.testing.assert_allclose(v, [1, 1, -1], atol=1e-12)
        self.assertTrue(np.isinf(res.cond_2))
        self.assertTrue(np.isfinite(res.cond_effective))
        text = analyze(exp)[2]
        self.assertIn("Dependencias lineales", text)

    def test_proportional_columns_nullspace_direction(self):
        res = S.svd_analysis(np.array([[1.0, 2.0], [2.0, 4.0], [3.0, 6.0]]))
        self.assertEqual(res.rank, 1)
        v = S.null_space(res)[:, 0]
        np.testing.assert_allclose(v / v[1], [-2, 1], atol=1e-12)

    def test_left_null_space(self):
        L = S.left_null_space(self.res)
        self.assertEqual(L.shape, (7, 2))
        np.testing.assert_allclose(L.T @ self.A, 0, atol=1e-12)

    def test_pinv_matches_numpy_and_penrose(self):
        P = S.pinv(self.res)
        np.testing.assert_allclose(P, np.linalg.pinv(self.A), atol=1e-10)
        np.testing.assert_allclose(self.A @ P @ self.A, self.A, atol=1e-12)
        np.testing.assert_allclose(P @ self.A @ P, P, atol=1e-12)

    def test_min_norm_solution_matches_lstsq(self):
        b = np.arange(1.0, 8.0)
        x = S.solve_min_norm(self.res, b)
        x_ref = np.linalg.lstsq(self.A, b, rcond=None)[0]
        np.testing.assert_allclose(x, x_ref, atol=1e-10)

    def test_eckart_young(self):
        for k in range(0, 6):
            k = min(k, len(self.res.S))
            Ak = S.low_rank(self.res, k)
            e2, ef = S.low_rank_error(self.res, k)
            self.assertAlmostEqual(np.linalg.norm(self.A - Ak, 2), e2, places=10)
            self.assertAlmostEqual(np.linalg.norm(self.A - Ak, "fro"), ef, places=10)
            self.assertEqual(np.linalg.matrix_rank(Ak) if k else 0, min(k, 5) if k else 0)

    def test_known_matrix(self):
        res = S.svd_analysis(np.diag([3.0, 2.0, 1.0]))
        np.testing.assert_allclose(res.S, [3, 2, 1])
        self.assertAlmostEqual(res.cond_2, 3.0)

    def test_rtol_changes_rank(self):
        res = S.svd_analysis(np.diag([1.0, 1e-8]), rtol=1e-6)
        self.assertEqual(res.rank, 1)
        self.assertEqual(S.svd_analysis(np.diag([1.0, 1e-8])).rank, 2)

    def test_bad_input(self):
        with self.assertRaises(ValueError):
            S.svd_analysis(np.array([[1.0, np.nan]]))
        with self.assertRaises(ValueError):
            S.svd_analysis(np.zeros((0, 3)))

    def test_zero_matrix(self):
        res = S.svd_analysis(np.zeros((2, 2)))
        self.assertEqual(res.rank, 0)
        self.assertTrue(np.isinf(res.cond_effective))
        np.testing.assert_array_equal(S.pinv(res), np.zeros((2, 2)))


class TestSchema(unittest.TestCase):
    def test_bad_version(self):
        d = raw(); d["schema_version"] = 99
        with self.assertRaises(SchemaError):
            parse_export(d)

    def test_missing_field(self):
        d = raw(); del d["machines"][0]["energy"]
        with self.assertRaisesRegex(SchemaError, "energy"):
            parse_export(d)

    def test_nonpositive_energy(self):
        d = raw(); d["machines"][0]["energy"] = 0
        with self.assertRaises(SchemaError):
            parse_export(d)

    def test_no_machines(self):
        d = raw(); d["machines"] = []
        with self.assertRaises(SchemaError):
            parse_export(d)

    def test_lua_empty_table_as_list(self):
        d = raw(); d["stats"]["output_counts"] = []; d["skipped"] = []
        e = parse_export(d)
        self.assertEqual(e.stats.consumed, {})
        self.assertEqual(e.skipped, {})

    def test_negative_counter_rejected(self):
        d = raw(); d["stats"]["input_counts"]["iron-plate"] = -1
        with self.assertRaises(SchemaError):
            parse_export(d)

    def test_missing_file(self):
        with self.assertRaises(SchemaError):
            load_export(DATA.parent / "nope.json")


class TestReport(unittest.TestCase):
    def test_report_runs(self):
        _, res, text = analyze(load_export(DATA))
        self.assertEqual(res.rank, 5)
        self.assertIn("linealmente independientes", text)
        self.assertIn("cons/prod", text)
        self.assertNotIn("DÉFICIT", text)

    def test_single_machine_factory(self):
        d = raw()
        d["machines"] = d["machines"][:1]
        _, res, text = analyze(parse_export(d))
        self.assertEqual(res.rank, 1)
        self.assertIn("linealmente independientes", text)


class TestRealExport(unittest.TestCase):
    """Regresión con un export REAL generado por el mod en Factorio 1.1 (base avanzada, tick 8 381 708)."""
    REAL = Path(__file__).parent / "data" / "real_export_factorio_1_1.json"

    def test_real_export(self):
        e = load_export(self.REAL)
        self.assertEqual(len(e.machines), 218)
        self.assertEqual(e.skipped, {"no_recipe": 1, "recipe_from_previous": 10})
        model = build_model(e)
        self.assertEqual(model.A.shape, (62, 53))         # 53 recetas, 62 ítems/fluidos
        res = S.svd_analysis(model.A)
        self.assertEqual(res.rank, 53)                      # rango columna completo
        self.assertLess(res.cond_2, 1e5)
        self.assertEqual(observed_rates(e), None)           # primer export: sin stats_prev
        # catalizador de Kovarex: 40 de 41 U-235 no se multiplican por productividad
        kov = next(g for g in model.processes if g.recipe == "kovarex-enrichment-process")
        self.assertEqual(max(p.ignored for p in kov.products), 40)
        # probabilidad: uranium-processing → 0.007 U-235 esperado por ciclo
        up = next(g for g in model.processes if g.recipe == "uranium-processing")
        self.assertAlmostEqual(next(p.amount for p in up.products if p.name == "uranium-235"), 0.007)


if __name__ == "__main__":
    unittest.main()
