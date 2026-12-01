"""Ejecuta las pruebas del mod en Lua (texlua) desde la suite de Python y comprueba la compatibilidad Lua <-> Python.

El motor matemático del mod está escrito en Lua puro y se valida contra NumPy/SciPy y contra este mismo motor Python.
Se omite si no hay `texlua` (intérprete de Lua 5.3 de TeX Live) en el entorno.
"""
import json
import shutil
import subprocess
import unittest
from pathlib import Path

import numpy as np

from factorysvd.io_schema import load_export
from factorysvd.matrices import build_model

ROOT = Path(__file__).resolve().parents[2]
TEXLUA = shutil.which("texlua")


def run_lua(name):
    return subprocess.run([TEXLUA, str(ROOT / "tests_lua" / name)], capture_output=True, text=True, timeout=300, cwd=ROOT)


@unittest.skipUnless(TEXLUA, "texlua no disponible")
class TestLuaSuites(unittest.TestCase):
    def check_suite(self, name):
        r = run_lua(name)
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-1000:])
        self.assertIn("0 fallos", r.stdout)

    def test_numeric_core_vs_numpy_scipy(self):
        self.check_suite("test_numeric.lua")

    def test_lua_engine_parity_with_python(self):
        self.check_suite("test_parity.lua")

    def test_simulator_catches_api_mistakes(self):
        self.check_suite("test_mock_selfcheck.lua")

    def test_full_mod_flow_on_simulator(self):
        self.check_suite("test_mod_flow.lua")

    def test_reference_data_is_fresh(self):
        """Los .lua de referencia se regeneran con Python: si cambian los datos de prueba, que se note."""
        import importlib.util
        spec = importlib.util.spec_from_file_location("gen", ROOT / "tools" / "make_lua_parity.py")
        gen = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(gen)
        before = (ROOT / "tests_lua" / "data_parity.lua").read_text(encoding="utf-8")
        gen.main()
        self.assertEqual((ROOT / "tests_lua" / "data_parity.lua").read_text(encoding="utf-8"), before,
                         "data_parity.lua desactualizado: ejecuta tools/make_lua_parity.py")

    def test_export_written_by_the_lua_mod_is_valid_for_python(self):
        """El JSON que escribe el mod (en Lua) lo entiende el motor Python y da la misma matriz A."""
        run_lua("test_mod_flow.lua")
        exported = ROOT / "tests_lua" / "_out" / "export_from_mod.json"
        self.assertTrue(exported.exists())
        from_mod = build_model(load_export(exported))
        reference = build_model(load_export(ROOT / "engine" / "tests" / "data" / "scenario_bottleneck.json"))
        self.assertEqual(from_mod.items, reference.items)
        self.assertEqual([g.label for g in from_mod.processes], [g.label for g in reference.processes])
        np.testing.assert_allclose(from_mod.A, reference.A, atol=1e-12)
        np.testing.assert_allclose(from_mod.capacity, reference.capacity, atol=1e-12)
        # el ingrediente faltante calculado en Lua coincide con el del escenario de referencia
        for gm, gr in zip(from_mod.processes, reference.processes):
            self.assertEqual(gm.missing_capacity, gr.missing_capacity, gm.label)
            self.assertEqual(gm.status_capacity, gr.status_capacity, gm.label)


if __name__ == "__main__":
    unittest.main()
