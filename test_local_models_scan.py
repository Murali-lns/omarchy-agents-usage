"""local-models-scan.py: which catalog coding models this machine can run."""

from pathlib import Path
import importlib.util
import json
import os
import tempfile
import unittest


ROOT = Path(__file__).parent


def load():
    spec = importlib.util.spec_from_file_location("local_models_scan", ROOT / "local-models-scan.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def recipe(name, runtime, **extra):
    base = {"id": f"{name.lower().replace(' ', '-')}-{runtime}", "kind": "text", "name": name,
            "runtime": runtime, "vendor": "qwen", "available": False, "best": False,
            "installed": False, "retired": False, "experimental": False,
            "reason": f"runtime {runtime} can't run on gpu"}
    base.update(extra)
    return base


class TestSummarise(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.scan = load()

    def test_runtimes_of_one_model_fold_into_one_line(self):
        out = self.scan.summarise([
            recipe("Qwen 27B", "gufo"),
            recipe("Qwen 27B", "llamacpp", available=True, memory_gib=12, download_gib=16.5,
                   context=131072, decode_tok_s=41.6),
        ], {})
        self.assertEqual(out["codingCount"], 1)
        self.assertEqual(out["blocked"], [])
        self.assertEqual(len(out["fits"]), 1)
        line = out["fits"][0]
        self.assertEqual(line["id"], "qwen-27b-llamacpp")
        self.assertEqual((line["memoryGib"], line["downloadGib"], line["context"]), (12.0, 16.5, 131072.0))

    def test_engine_best_pick_comes_first(self):
        out = self.scan.summarise([
            recipe("Small", "a", available=True),
            recipe("Big", "b", available=True, best=True),
        ], {})
        self.assertEqual([line["name"] for line in out["fits"]], ["Big", "Small"])
        self.assertTrue(out["fits"][0]["best"])

    def test_nothing_fits_lists_every_model_as_blocked(self):
        out = self.scan.summarise([recipe("A", "x"), recipe("B", "y")], {"ram_total_gib": 15.4, "vram_total_gib": 4.0})
        self.assertEqual(out["fits"], [])
        self.assertEqual([line["name"] for line in out["blocked"]], ["A", "B"])
        self.assertEqual(out["hardware"], {"ramGib": 15.4, "vramGib": 4.0})

    def test_non_coding_retired_and_experimental_models_are_left_out(self):
        out = self.scan.summarise([
            recipe("Image", "sd", kind="image", available=True),
            recipe("Old", "x", retired=True, available=True),
            recipe("Trial", "x", experimental=True, available=True),
        ], {})
        self.assertEqual((out["codingCount"], out["fits"], out["blocked"]), (0, [], []))

    def test_ram_spill_is_preferred_over_vram_size(self):
        out = self.scan.summarise([recipe("M", "x", available=True, memory_gib=6, ram_gib=9)], {})
        self.assertEqual(out["fits"][0]["memoryGib"], 9.0)

    def test_garbage_input_never_raises(self):
        out = self.scan.summarise({"not": "a list"}, ["bad"])
        self.assertEqual((out["fits"], out["blocked"], out["hardware"]["ramGib"]), ([], [], None))


class TestScanFiles(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.scan = load()

    def test_missing_catalog_reports_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(self.scan.scan(Path(tmp)), {"ok": False, "reason": "missing"})

    def test_symlinked_catalog_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            real = Path(tmp) / "real.json"
            real.write_text("[]")
            os.symlink(real, Path(tmp) / "list.json")
            self.assertEqual(self.scan.scan(Path(tmp))["reason"], "unreadable")

    def test_oversized_catalog_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "list.json").write_bytes(b"[" + b" " * (self.scan.MAX_CATALOG_BYTES + 1) + b"]")
            self.assertEqual(self.scan.scan(Path(tmp))["reason"], "unreadable")

    def test_missing_status_still_lists_the_catalog(self):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "list.json").write_text(json.dumps([recipe("A", "x", available=True)]))
            out = self.scan.scan(Path(tmp))
            self.assertTrue(out["ok"])
            self.assertEqual(out["fits"][0]["name"], "A")


class TestPanelWiring(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.main = (ROOT / "Main.qml").read_text(encoding="utf-8")
        cls.panel = (ROOT / "Panel.qml").read_text(encoding="utf-8")

    def test_scan_runs_supervised_with_a_deadline(self):
        self.assertIn("root.supervisedCommand([root.binPython3, root.localModelsScanPath])", self.main)
        self.assertIn("root.killLeaked(localModelsProcess, localModelsExitGuard)", self.main)

    def test_panel_refreshes_on_open_and_shows_the_section(self):
        self.assertIn("usage.refreshLocalModels()", self.panel)
        self.assertIn('text: "LOCAL MODELS · THIS PC"', self.panel)
        self.assertIn("visible: root.localCatalog.ok === true", self.panel)


if __name__ == "__main__":
    unittest.main()
