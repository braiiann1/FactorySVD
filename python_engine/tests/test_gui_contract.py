"""Contrato Python <-> Lua: los campos que lee gui.lua deben existir en el payload, y el Lua debe pasar el verificador estático."""
import importlib.util
import json
import re
import unittest
from pathlib import Path

from factorysvd.gui_payload import build_payload, encode
from factorysvd.io_schema import load_export

ROOT = Path(__file__).resolve().parents[2]
D = Path(__file__).parent / "data"
GUI = (ROOT / "mod" / "factorysvd" / "gui.lua").read_text(encoding="utf-8")

# claves que gui.lua lee, por sección (si cambias una en un lado, esta prueba falla)
EXPECTED = {
    "summary": ["machines", "processes", "items", "efficiency", "n_alta", "n_media", "n_info", "causes"],
    "svd": ["m", "n", "rank", "tol", "cond", "cond_scaled", "k95", "null_dim", "sv", "comps", "deps", "reading"],
    "comp": ["k", "sigma", "energy", "items", "procs"],
    "diag": ["notes", "findings", "omitted", "chains"],
    "finding": ["c", "s", "t", "x", "e"],
    "opt": ["title", "ok", "status", "msg", "violation", "levels", "machines", "rows", "binding", "kind"],
    "level": ["item", "theoretical", "max_possible", "observed", "snapshot", "recommended"],
    "machine": ["p", "n", "uv", "kinds"],
    "row": ["process", "cap", "now", "rec", "delta", "add", "why"],
    "binding": ["type", "name", "v"],
}


def load_checker():
    spec = importlib.util.spec_from_file_location("lua_check", ROOT / "tools" / "lua_check.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class TestContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        e = load_export(D / "scenario_bottleneck.json")
        cls.p = json.loads(encode(build_payload(e, targets={"electronic-circuit": 3.0}, maximize={"electronic-circuit": 1.0})))
        cls.opt = cls.p["opt"][0]

    def keys_of(self, section):
        p, o = self.p, self.opt
        return {
            "summary": p["summary"], "svd": p["svd"], "comp": p["svd"]["comps"][0], "diag": p["diag"],
            "finding": p["diag"]["findings"][0], "opt": self.p["opt"][1] | {"kind": 1, "violation": 0},
            "level": o["levels"][0], "machine": self.p["opt"][1]["machines"][0], "row": self.p["opt"][1]["rows"][0],
            "binding": o["binding"][0],
        }[section]

    def test_every_key_is_produced_and_consumed(self):
        for section, keys in EXPECTED.items():
            produced = self.keys_of(section)
            for k in keys:
                self.assertIn(k, produced, f"el payload no produce '{section}.{k}'")
                self.assertRegex(GUI, r"\b" + re.escape(k) + r"\b", f"gui.lua no usa '{section}.{k}'")

    def test_payload_version_matches_gui(self):
        self.assertEqual(self.p["v"], 1)
        self.assertIn("data.v ~= 1", GUI)

    def test_lua_static_checks_pass(self):
        chk = load_checker()
        for f in sorted((ROOT / "mod" / "factorysvd").glob("*.lua")):
            self.assertEqual(chk.check(str(f)), [], f.name)

    def test_gui_element_names_are_consistent(self):
        control = (ROOT / "mod" / "factorysvd" / "control.lua").read_text(encoding="utf-8")
        for name in re.findall(r'name == "(factorysvd_\w+)"', control):
            self.assertIn(f'"{name}"', GUI, f"control.lua escucha '{name}' pero gui.lua no lo crea")

    def test_mod_files_present(self):
        for f in ("info.json", "control.lua", "data.lua", "settings.lua", "export.lua", "gui.lua", "i18n.lua", "testfactory.lua", "numeric.lua", "model.lua",
                  "analysis.lua", "diagnose.lua", "optimize.lua", "engine.lua", "locale/en/locale.cfg", "locale/es/locale.cfg"):
            self.assertTrue((ROOT / "mod" / "factorysvd" / f).exists(), f)
        info = json.loads((ROOT / "mod" / "factorysvd" / "info.json").read_text(encoding="utf-8"))
        self.assertEqual(info["factorio_version"], "2.1")

    def test_locale_keys_are_complete_and_in_sync(self):
        """Toda clave usada por el Lua existe en inglés y español, y ambos idiomas tienen las mismas claves."""
        mod = ROOT / "mod" / "factorysvd"

        def parse_locale(path):
            section, out = None, {}
            for raw in path.read_text(encoding="utf-8").splitlines():
                line = raw.strip()
                if not line or line.startswith("#"):
                    continue
                if line.startswith("[") and line.endswith("]"):
                    section = line[1:-1]
                elif "=" in line and section == "factorysvd":
                    out[line.split("=", 1)[0].strip()] = line.split("=", 1)[1]
            return out

        en = parse_locale(mod / "locale" / "en" / "locale.cfg")
        es = parse_locale(mod / "locale" / "es" / "locale.cfg")

        prefixes = r"(?:gui|summary|diag|svd|opt|adv|status|command|cat|tab|state|cause|error)"
        used = set()
        for f in mod.glob("*.lua"):
            text = f.read_text(encoding="utf-8")
            used.update(re.findall(r'I\.s\("([^"]+)"', text))
            used.update(re.findall(r'"(' + prefixes + r'\.[a-z_0-9]+)"', text))
        i18n = (mod / "i18n.lua").read_text(encoding="utf-8")
        for table, prefix in (("STATE_KEYS", "state."), ("CAUSE_KEYS", "cause.")):
            m = re.search(r"local " + table + r" = \{(.*?)\}", i18n, re.S)
            self.assertIsNotNone(m, f"i18n.lua no define {table}")
            for name in re.findall(r'([a-z_0-9]+) = true', m.group(1)):
                used.add(prefix + name)
        used = {k.replace(".", "-") for k in used}

        self.assertEqual(set(en), set(es), "inglés y español no tienen las mismas claves")
        self.assertEqual(used - set(en), set(), "faltan claves en locale/en")
        self.assertEqual(set(en) - used, set(), "claves de locale/en sin uso en el Lua")


if __name__ == "__main__":
    unittest.main()
