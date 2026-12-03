import importlib.util
import json
import unittest
from pathlib import Path

import numpy as np

from factorysvd.diagnose import diagnose, format_report
from factorysvd.io_schema import load_export, parse_export, with_previous
from factorysvd.matrices import build_model, observed_rates
from factorysvd.observed import efficiency_series, estimate_activity

D = Path(__file__).parent / "data"
ROOT = Path(__file__).resolve().parents[2]


def scenario(factors=None):
    spec = importlib.util.spec_from_file_location("make_scenario", ROOT / "tools" / "make_scenario.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return parse_export(mod.build(factors))


def find(diag, category, subject):
    return [f for f in diag.findings if f.category == category and f.subject == subject]


class TestScenarioKnownAnswers(unittest.TestCase):
    """Escenario sintético: cobre saturado → cable sin cobre → circuitos sin cable; cofres con casos distintos."""

    @classmethod
    def setUpClass(cls):
        cls.export = load_export(D / "scenario_bottleneck.json")
        cls.diag = diagnose(cls.export)

    def test_schema_new_fields(self):
        e = self.export
        self.assertEqual(len(e.history), 6)
        self.assertEqual({tuple(m.missing) for m in e.machines if m.missing}, {("copper-plate",), ("copper-cable",)})
        self.assertIsNone(next(m for m in e.machines if m.status == "working").missing)
        self.assertEqual(e.inventories.total("iron-plate"), 7100)   # 4000 + 3000 + 100 en el solicitante
        self.assertEqual(e.inventories.total("iron-plate", where=lambda n: "storage" in n), 3000)

    def test_capacity_bottleneck_root_cause(self):
        f = find(self.diag, "cuello_de_botella", "copper-plate")
        self.assertEqual(len(f), 1)
        self.assertEqual(f[0].severity, "alta")
        self.assertEqual(self.diag.root_causes["copper-plate"], "capacidad")
        # demanda: 2 máquinas v0.75 sin cobre = 1.5 u.v. × 2 ud/s/u.v. = 3 ud/s → 3/0.3125 = 9.6 u.v. → 10 hornos de v=1
        self.assertTrue(any("9.60 u.v." in e and "10 máquinas" in e for e in f[0].evidence))

    def test_consequence_chain(self):
        self.assertEqual(self.diag.root_causes["copper-cable"], "consecuencia")
        self.assertIn("copper-cable ← copper-plate", self.diag.chains[0])
        self.assertFalse(find(self.diag, "cuello_de_botella", "iron-plate"))   # no hay escasez de hierro

    def test_underused_reasons(self):
        self.assertEqual(find(self.diag, "infrautilizada", "iron-stick")[0].severity, "alta")      # sin energía
        gear = find(self.diag, "infrautilizada", "iron-gear-wheel")[0]
        self.assertEqual(gear.severity, "info")                                                    # producto final bloqueado
        self.assertIn("producto final", gear.summary)
        circ = find(self.diag, "infrautilizada", "electronic-circuit")[0]                         # 25 % trabajando < umbral 30 %
        self.assertEqual(circ.severity, "info")
        self.assertIn("consecuencia", circ.summary)
        self.assertTrue(any("copper-cable" in e for e in circ.evidence))                           # …y dice qué le falta
        self.assertFalse(find(self.diag, "infrautilizada", "copper-cable"))                        # 33 % trabajando: sobre el umbral

    def test_chest_logistics(self):
        iron = find(self.diag, "logistica", "iron-plate")
        self.assertEqual(len(iron), 1)                 # pedido 400, hay 100, faltan 300; el almacén tiene 3000
        self.assertIn("faltan 300.0", iron[0].evidence[0])
        circ = find(self.diag, "recurso_insuficiente", "electronic-circuit")
        self.assertEqual(len(circ), 1)                 # pedido 200, hay 50, proveedores 0 → falta producción
        self.assertIn("faltan 150.0", circ[0].evidence[0])
        self.assertTrue(find(self.diag, "logistica", "iron-chest"))                    # 8/320 huecos libres
        self.assertFalse(find(self.diag, "logistica", "logistic-chest-storage"))      # 40/96 libres

    def test_constant_regime_efficiency(self):
        series = efficiency_series(build_model(self.export), self.export)
        self.assertEqual(len(series), 3)
        # Σ velocidades trabajando = 8 + 6 + 0.75 + 0.75 = 15.5 de 21.75 u.v. instaladas
        for _, act in series:
            self.assertAlmostEqual(act.efficiency, 15.5 / 21.75, delta=0.01)
            self.assertLess(act.rel_residual, 0.01)
        self.assertTrue(np.all(act.identified))

    def test_report_text(self):
        text = format_report(self.diag)
        for needle in ("CUELLOS DE BOTELLA", "LOGÍSTICA", "RECURSOS INSUFICIENTES", "EFICIENCIA", "copper-cable ← copper-plate"):
            self.assertIn(needle, text)


class TestEfficiencyTrend(unittest.TestCase):
    def test_decreasing_efficiency_detected(self):
        exp = scenario([1.0, 1.0, 0.8, 0.8, 0.6, 0.6])
        series = efficiency_series(build_model(exp), exp)
        etas = [a.efficiency for _, a in series]
        base = 15.5 / 21.75
        for eta, f in zip(etas, (1.0, 0.8, 0.6)):
            self.assertAlmostEqual(eta, base * f, delta=0.01)
        d = diagnose(exp)
        ev = find(d, "eficiencia", "global")[0].evidence
        self.assertTrue(any("tendencia" in e and "-" in e for e in ev))

    def test_counter_reset_invalidates_window(self):
        raw = json.loads((D / "scenario_bottleneck.json").read_text())
        raw["history"][2]["input_counts"]["iron-plate"] = 0          # contador que "baja" (partida recargada)
        exp = parse_export(raw)
        self.assertLess(len(efficiency_series(build_model(exp), exp)), 3)


class TestGracefulDegradation(unittest.TestCase):
    """Los exports reales antiguos (mod v0.1) no traen ingredientes faltantes ni cofres ni historial."""

    @classmethod
    def setUpClass(cls):
        later = load_export(D / "real_export_factorio_1_1.json")
        earlier = load_export(D / "real_export_factorio_1_1_earlier.json")
        cls.export = with_previous(later, earlier)
        cls.diag = diagnose(cls.export)

    def test_notes_and_no_invented_findings(self):
        notes = " ".join(self.diag.notes)
        self.assertIn("ingredientes faltantes", notes)
        self.assertIn("inventarios de cofres", notes)
        self.assertIn("Ventana de observación corta", notes)
        self.assertFalse([f for f in self.diag.findings if f.category in ("cuello_de_botella", "recurso_insuficiente", "logistica")])

    def test_fluid_only_process_is_not_identifiable(self):
        model = build_model(self.export)
        act = estimate_activity(model, observed_rates(self.export))
        j = next(j for j, g in enumerate(model.processes) if g.recipe == "advanced-oil-processing")
        self.assertFalse(act.identified[j])
        self.assertTrue(np.isnan(act.utilization[j]))
        f = find(self.diag, "infrautilizada", "advanced-oil-processing")[0]
        self.assertTrue(any("no identificable" in e for e in f.evidence))

    def test_real_utilization_plausible(self):
        model = build_model(self.export)
        act = estimate_activity(model, observed_rates(self.export))
        i = [g.recipe for g in model.processes].index("iron-plate")
        self.assertGreater(act.utilization[i], 0.5)       # placas de hierro: observado 79 % de la placa
        self.assertTrue(np.all((act.utilization[act.identified] >= -1e-9) & (act.utilization[act.identified] <= 1 + 1e-9)))


class TestSchemaNewFields(unittest.TestCase):
    def test_lua_empty_tables_and_defaults(self):
        raw = json.loads((D / "scenario_bottleneck.json").read_text())
        raw["inventories"]["groups"]["iron-chest"]["contents"] = []       # table_to_json de {} → []
        raw["inventories"]["groups"]["iron-chest"]["requests"] = []
        raw["machines"][0]["missing"] = []
        raw["history"] = []
        e = parse_export(raw)
        self.assertEqual(e.history, ())
        self.assertEqual(e.machines[0].missing, ())
        self.assertEqual(next(g for g in e.inventories.groups if g.name == "iron-chest").contents, {})

    def test_old_exports_still_parse(self):
        e = load_export(D / "sample_small_factory.json")
        self.assertIsNone(e.inventories)
        self.assertEqual(e.history, ())
        self.assertTrue(all(m.missing is None for m in e.machines))

    def test_with_previous_carries_inventories(self):
        cur = load_export(D / "scenario_bottleneck.json")
        old = load_export(D / "real_export_factorio_1_1_earlier.json")
        with self.assertRaises(Exception):
            with_previous(cur, old)        # superficies/ticks incompatibles → error, no silencio


if __name__ == "__main__":
    unittest.main()
