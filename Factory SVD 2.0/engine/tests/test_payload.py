import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path

import numpy as np

from factorysvd.cli import main
from factorysvd.gui_payload import _clean, build_payload, encode, gui_text
from factorysvd.io_schema import load_export, with_previous

D = Path(__file__).parent / "data"


class TestGuiText(unittest.TestCase):
    def test_symbols_and_accents(self):
        self.assertEqual(gui_text("a ← b ≈ c ≥ d"), "a <- b ~ c >= d")
        self.assertEqual(gui_text("máquinas, ñandú, producción"), "máquinas, ñandú, producción")   # Latin-1 intacto
        self.assertEqual(gui_text("日本"), "??")
        self.assertEqual(gui_text("κ=3 σ₁"), "cond=3 s?")                                           # subíndice no soportado → ?

    def test_clean_numbers(self):
        out = _clean({"a": float("nan"), "b": np.float64(1.23456789), "c": np.int64(3), "d": [float("inf")]})
        self.assertIsNone(out["a"]); self.assertEqual(out["b"], 1.23457); self.assertEqual(out["c"], 3); self.assertEqual(out["d"], [None])


class TestScenarioPayload(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.export = load_export(D / "scenario_bottleneck.json")
        cls.p = build_payload(cls.export, targets={"electronic-circuit": 3.0}, maximize={"electronic-circuit": 1.0})
        cls.text = encode(cls.p)

    def test_roundtrip_and_charset(self):
        back = json.loads(self.text)                      # lo que hará game.json_to_table
        self.assertEqual(back["v"], 1)
        self.assertEqual(back["tick"], self.export.tick)
        self.assertTrue(all(ord(c) < 256 for c in self.text))
        self.assertNotIn("\n", self.text)                 # una sola línea: se pega en un cuadro de texto
        self.assertLess(len(self.text.encode()), 60000)

    def test_sections(self):
        b = json.loads(self.text)
        self.assertEqual(b["summary"]["machines"], 25)
        self.assertIn(["copper-plate", "capacidad"], b["summary"]["causes"])
        self.assertEqual(b["svd"]["rank"], 6)
        self.assertEqual(len(b["svd"]["sv"]), 6)
        self.assertEqual(len(b["svd"]["comps"]), 3)
        self.assertAlmostEqual(sum(c["energy"] for c in b["svd"]["comps"]) <= 1.0 and 1.0, 1.0)
        subjects = {(f["c"], f["t"]) for f in b["diag"]["findings"]}
        self.assertIn(("cuello_de_botella", "copper-plate"), subjects)
        self.assertIn(("recurso_insuficiente", "electronic-circuit"), subjects)

    def test_optimization_blocks(self):
        b = json.loads(self.text)
        mx, tg = b["opt"]
        self.assertEqual(mx["kind"], "max"); self.assertTrue(mx["ok"])
        self.assertAlmostEqual(mx["objective"], 1.25, places=5)
        self.assertEqual({k for k in mx["levels"][0]}, {"item", "theoretical", "max_possible", "observed", "snapshot", "recommended"})
        self.assertEqual(tg["kind"], "target"); self.assertTrue(tg["ok"])
        # 3 circuit/s: cobre 14.4 u.v. (hay 6 → +8.4) y hierro 9.6 u.v. (hay 8 → +1.6) = 10.0; hornos de v=1: 9 + 2
        self.assertAlmostEqual(tg["objective"], 10.0, places=5)
        self.assertEqual({m["p"]: m["n"] for m in tg["machines"]}, {"copper-plate": 9, "iron-plate": 2})
        self.assertEqual(tg["rows"][0]["process"], "copper-plate")      # las ampliaciones van primero
        self.assertGreater(tg["rows"][0]["add"], 8.3)

    def test_infeasible_block_has_no_rows(self):
        p = build_payload(self.export, targets={"electronic-circuit": 3.0}, availability={"copper-ore": 1.0})
        blk = json.loads(encode(p))["opt"][0]
        self.assertFalse(blk["ok"]); self.assertEqual(blk["status"], "infeasible")
        self.assertNotIn("rows", blk); self.assertTrue(blk["msg"])

    def test_no_optimization_requested(self):
        self.assertEqual(build_payload(self.export)["opt"], [])

    def test_size_limit_trims_then_raises(self):
        big = encode(self.p)
        small = encode(self.p, max_bytes=len(big.encode()) - 400)
        self.assertLess(len(small.encode()), len(big.encode()))
        self.assertGreater(json.loads(small)["diag"]["omitted"], 0)
        with self.assertRaises(ValueError):
            encode(self.p, max_bytes=100)


class TestRealPayload(unittest.TestCase):
    def test_old_export_payload_carries_data_notes(self):
        e = with_previous(load_export(D / "real_export_factorio_1_1.json"), load_export(D / "real_export_factorio_1_1_earlier.json"))
        b = json.loads(encode(build_payload(e, maximize={"electronic-circuit": 1.0}, availability={"iron-ore": 24.07, "copper-ore": 3.4})))
        self.assertEqual(b["svd"]["rank"], 53)
        self.assertEqual(b["svd"]["null_dim"], 0)
        self.assertTrue(any("ingredientes faltantes" in n for n in b["diag"]["notes"]))
        self.assertTrue(b["opt"][0]["ok"])
        self.assertLess(len(json.dumps(b).encode()), 60000)

    def test_cli_writes_file(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d) / "p.json"
            err = io.StringIO()
            with contextlib.redirect_stderr(err):
                rc = main(["gui-payload", str(D / "scenario_bottleneck.json"), "--target", "electronic-circuit=3", "--out", str(out)])
            self.assertEqual(rc, 0)
            self.assertEqual(json.loads(out.read_text(encoding="utf-8"))["v"], 1)
            self.assertIn("bytes", err.getvalue())

    def test_cli_bad_args(self):
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            rc = main(["gui-payload", str(D / "scenario_bottleneck.json"), "--target", "nope=1"])
        self.assertEqual(rc, 2)


if __name__ == "__main__":
    unittest.main()
