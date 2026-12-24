"""Structural checks for the panel settings view, default tab, and harness switches.

Main.qml and Panel.qml depend on a running Quickshell/Omarchy session, so these
checks pin the source-level contract of the settings page without loading it.
"""

from pathlib import Path
import json
import re
import unittest


ROOT = Path(__file__).parent
PANEL_PATH = ROOT / "Panel.qml"
MAIN_PATH = ROOT / "Main.qml"
MANIFEST_PATH = ROOT / "manifest.json"


class TestQmlSettingsPage(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.panel = PANEL_PATH.read_text(encoding="utf-8")
        cls.main = MAIN_PATH.read_text(encoding="utf-8")
        cls.manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))

    @staticmethod
    def block(source: str, start_marker: str, end_marker: str) -> str:
        start = source.index(start_marker)
        end = source.index(end_marker, start)
        return source[start:end]

    def test_icon_lists_name_exactly_the_shipped_marks(self):
        """The panel names its marks instead of probing, so the lists must match assets/."""
        def ids(name):
            body = self.block(self.panel, f"readonly property var {name}: [", "]")
            return set(re.findall(r'"([a-z-]+)"', body))

        assets = ROOT / "assets"
        raster, vector, single = ids("rasterMarkIds"), ids("vectorMarkIds"), ids("singleMarkIds")
        shipped = {path.stem for path in assets.iterdir()
                   if path.suffix in (".png", ".svg") and not path.stem.endswith("-light")}
        self.assertEqual(raster | vector, shipped - {"hermes-usage-panel"})
        self.assertEqual(raster & vector, set())
        self.assertLessEqual(single, vector)
        for mark in raster | vector:
            extension = ".png" if mark in raster else ".svg"
            with self.subTest(mark=mark):
                self.assertTrue((assets / (mark + extension)).is_file())
                self.assertEqual((assets / (mark + "-light" + extension)).is_file(), mark not in single)

    def test_light_surfaces_get_the_light_twin_first(self):
        resolver = self.block(self.panel, "function iconCandidatesForProvider", "\n  // Nothing to report")
        self.assertIn("colorLuminance(surfaceColor || Color.background) >= 0.5", resolver)
        self.assertLess(resolver.index('base + "-light" + extension'), resolver.index("base + extension"))

    def test_settings_view_is_reachable_and_reversible(self):
        """The gear and the `s` key open settings; Esc and Back leave it."""
        self.assertIn('text: "\\uf013"', self.panel)
        self.assertIn("onClicked: root.settingsView = !root.settingsView", self.panel)
        self.assertIn('else if (t === "s" || t === "S") root.settingsView = !root.settingsView',
                      self.panel)
        self.assertIn("onCloseRequested: if (root.settingsView) root.settingsView = false",
                      self.panel)
        self.assertIn("onClicked: root.settingsView = false", self.panel)
        self.assertIn('text: "SETTINGS"', self.panel)
        self.assertIn('text: "HARNESSES"', self.panel)
        self.assertIn('text: "DEFAULT TAB ON OPEN"', self.panel)

    def test_settings_writes_go_through_the_widget_settings_api(self):
        """Persistence must reuse the shell's own inline-entry writer."""
        persist = self.block(self.panel, "function persistSettings",
                             "\n  // The harness list mixes")
        self.assertIn("root.bar.shell.updateEntryInline(root.moduleName, base)", persist)
        self.assertIn("root.settingsOverride = overrides", persist)

    def test_harness_switch_writes_the_providers_map(self):
        toggler = self.block(self.panel, "function setHarnessEnabled",
                             "\n  readonly property string defaultProviderId")
        self.assertIn("updated.enabled = enabled === true", toggler)
        self.assertIn("root.persistSettings({ providers: next })", toggler)
        self.assertIn("root.effectiveSettings.providers", toggler)

    def test_default_provider_is_applied_on_open_and_read_from_settings(self):
        opened = self.block(self.panel, "onOpenedChanged: if (opened) {",
                            "\n  Main {")
        self.assertIn("root.applyDefaultProvider()", opened)
        applier = self.block(self.panel, "function applyDefaultProvider",
                             "\n\n  // Countdowns and")
        self.assertIn("root.selectedProviderId = wanted", applier)
        self.assertIn('String(root.settingValue("defaultProvider", ""))', self.panel)

    def test_disabling_every_harness_cannot_strand_the_settings_view(self):
        """The bar icon must stay reachable while any harness is switched off."""
        self.assertIn("visible: providers.length > 0 || root.hasDisabledHarnesses", self.panel)
        self.assertIn("readonly property bool hasDisabledHarnesses", self.panel)

    def test_main_pins_the_default_provider_first(self):
        pin = self.block(self.main, "// The configured default provider is pinned first",
                         "return result")
        self.assertIn('String(root.setting("defaultProvider", ""))', pin)
        self.assertIn("result.splice(pin, 1)[0]", pin)
        self.assertIn("result.unshift(movedProvider)", pin)

    def test_main_lists_known_provider_ids_for_the_settings_page(self):
        known = self.block(self.main, "readonly property var knownProviderIds",
                           "\n  function providerEnabled")
        self.assertIn("root.isRetiredProviderId(id)", known)
        self.assertIn("out.push(id)", known)

    def test_icon_walk_advances_only_within_the_same_walk(self):
        """A stale deferred step must not skip the next provider's walk.

        The advance is deferred (binding-loop detector) and guarded by the
        candidate key and index captured at error time; without the guard a
        pending step from the previous provider hijacked the next walk and
        stranded the mark on its dead last candidate.
        """
        self.assertIn("var keyAtError = heroMark.candidatesKey", self.panel)
        self.assertIn("if (heroMark.candidatesKey !== keyAtError) return", self.panel)
        self.assertIn("if (heroMark.candidateIndex !== indexAtError) return", self.panel)
        self.assertIn("var keyAtError = candidatesKey", self.panel)
        self.assertIn("if (candidatesKey !== keyAtError) return", self.panel)
        self.assertIn("if (candidateIndex !== indexAtError) return", self.panel)

    def test_manifest_declares_the_default_provider_setting(self):
        defaults = self.manifest["barWidget"]["defaults"]
        self.assertEqual(defaults["defaultProvider"], "")
        schema_keys = [entry.get("key") for entry in self.manifest["barWidget"].get("schema", [])]
        self.assertIn("defaultProvider", schema_keys)

    def test_provider_logo_image_assets_exist(self):
        """Every supported harness must provide raster PNG marks for runtime panels."""
        assets = ROOT / "assets"
        for provider_id in ("claude", "codex", "grok", "hermes", "antigravity"):
            with self.subTest(provider_id=provider_id):
                self.assertTrue((assets / f"{provider_id}.png").is_file())
                self.assertTrue((assets / f"{provider_id}-light.png").is_file())


    def test_stale_agy_duplicate_is_retired(self):
        """The plugin owns Antigravity; Omarchy's stale agy record must not list twice."""
        self.assertIn('readonly property var retiredProviderIds: ["agy"]', self.main)
        harness = self.block(self.panel, "readonly property var harnessIds", "\n  function harnessEnabled")
        self.assertIn("!usage.isRetiredProviderId(key)", harness)

    def test_settings_names_come_from_the_records(self):
        names = self.block(self.main, "function friendlyProviderDisplayName", "\n  function displayProvider")
        self.assertIn("root.knownProviderNames[raw]", names)

    def test_harness_list_is_searchable(self):
        self.assertIn("model: root.visibleHarnessIds", self.panel)
        self.assertIn("blocked: harnessSearch.activeFocus", self.panel)
        self.assertIn('else if (t === "/" && root.settingsView) harnessSearch.forceActiveFocus()', self.panel)
        self.assertIn('if (!settingsView) harnessQuery = ""', self.panel)

    def test_every_stock_provider_has_a_mark(self):
        assets = ROOT / "assets"
        for provider_id in ("copilot", "cursor", "deepseek", "devin", "grokbot", "kimchi", "kimi",
                            "local", "minimax", "muse", "ollama", "opencode", "opencode-go",
                            "openrouter", "qwen", "synthetic", "vibe", "zai", "fireworks"):
            with self.subTest(provider_id=provider_id):
                self.assertTrue((assets / f"{provider_id}.svg").is_file()
                                or (assets / f"{provider_id}.png").is_file())

if __name__ == "__main__":
    unittest.main()
