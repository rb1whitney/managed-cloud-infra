"""Offline checks for the secret generator: rules engine and store handling (no cloud, no cluster)."""

import base64
import contextlib
import io
import json
import string
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "bin"))
import deployments  # noqa: E402
import generate_secrets as gs  # noqa: E402

CONFIG = ROOT / "config/secrets.json"


def config(rules, secrets=None, bits=64):
    return {"min_entropy_bits": bits, "rules": rules,
            "secrets": secrets or {"s": {"keys": {"K": next(iter(rules))}}}}


class FakeRunner:
    """Records every command. `existing` maps a secret name to the values it already holds."""

    def __init__(self, existing=None, fail=None):
        self.calls, self.existing, self.fail = [], dict(existing or {}), fail

    def __call__(self, cmd, stdin=None):
        self.calls.append((cmd, stdin))
        if self.fail:
            return subprocess.CompletedProcess(cmd, 254, "", self.fail)
        text = " ".join(cmd)
        if "list-secret-version-ids" in text:
            name = cmd[cmd.index("--secret-id") + 1]
            versions = [{"VersionStages": ["AWSCURRENT"]}] if name in self.existing else []
            return subprocess.CompletedProcess(cmd, 0, json.dumps({"Versions": versions}), "")
        if "get-secret-value" in text:
            name = cmd[cmd.index("--secret-id") + 1]
            return subprocess.CompletedProcess(cmd, 0, json.dumps(self.existing[name]), "")
        if cmd[:3] == ["kubectl", "get", "secret"]:
            values = self.existing.get(cmd[3])
            data = {k: base64.b64encode(v.encode()).decode() for k, v in (values or {}).items()}
            return subprocess.CompletedProcess(cmd, 0, json.dumps({"data": data}) if values else "", "")
        return subprocess.CompletedProcess(cmd, 0, "", "")

    def writes(self):
        return [(c, s) for c, s in self.calls if s is not None]


class TestRulesEngine(unittest.TestCase):
    def test_shipped_config_is_valid_and_obeys_its_rules(self):
        cfg = gs.load_config(CONFIG)
        rule = gs.resolve_rule(cfg, "database-password")
        for _ in range(200):
            value = gs.generate(rule)
            self.assertEqual(len(value), rule["length"])
            self.assertIn(value[0], string.ascii_letters)
            for cls in (string.ascii_lowercase, string.ascii_uppercase, string.digits, rule["symbols"]):
                self.assertTrue(set(value) & set(cls), value)

    def test_values_differ(self):
        rule = gs.resolve_rule(gs.load_config(CONFIG), "api-key")
        self.assertEqual(len({gs.generate(rule) for _ in range(100)}), 100)

    def test_exclude_prefix_and_max_repeat(self):
        cfg = config({"r": {"alphabet": ["lower"], "length": 30, "exclude": "abc",
                            "prefix": "k_", "max_repeat": 1}})
        for _ in range(200):
            value = gs.generate(gs.resolve_rule(cfg, "r"))
            self.assertTrue(value.startswith("k_"))
            body = value[2:]
            self.assertEqual(len(body), 30)
            self.assertFalse(set(body) & set("abc"))
            self.assertFalse(any(a == b for a, b in zip(body, body[1:])))

    def test_extends_overrides_parent(self):
        cfg = config({"base": {"alphabet": ["hex"], "length": 64}, "child": {"extends": "base", "length": 32}})
        rule = gs.resolve_rule(cfg, "child")
        self.assertEqual((rule["alphabet"], rule["length"]), (["hex"], 32))

    def test_rejects_bad_configs(self):
        good = {"alphabet": ["lower"], "length": 32}
        bad = {
            "weak": config({"r": {"alphabet": ["digits"], "length": 6}}),
            "typo": config({"r": {**good, "lenght": 3}}),
            "class": config({"r": {**good, "alphabet": ["emoji"]}}),
            "require": config({"r": {**good, "require": {"digits": 1}}}),
            "impossible": config({"r": {**good, "require": {"lower": 33}}}),
            "cycle": config({"r": {"extends": "r"}}),
            "missing": config({"r": good}, {"s": {"keys": {"K": "nope"}}}),
        }
        for label, cfg in bad.items():
            with self.subTest(label), self.assertRaises(gs.ConfigError):
                gs.validate(cfg)


class TestShape(unittest.TestCase):
    """The config decides what a value looks like."""

    def make(self, rule, classes=None, bits=64):
        cfg = config({"r": rule}, bits=bits)
        if classes:
            cfg["classes"] = classes
        gs.validate(cfg)
        return gs.resolve_rule(cfg, "r")

    def test_app_api_key_is_32_characters(self):
        cfg = gs.load_config(CONFIG)
        value = gs.generate(gs.resolve_rule(cfg, cfg["secrets"]["cloud-boot-app"]["keys"]["APP_API_KEY"]))
        self.assertRegex(value, r"^[A-Za-z0-9]{32}$")

    def test_format_places_literals_and_random_blocks(self):
        rule = self.make({"format": "app_{upper:4}-{digits:4}-{any:16}", "alphabet": ["lower"]})
        for _ in range(50):
            self.assertRegex(gs.generate(rule), r"^app_[A-Z]{4}-[0-9]{4}-[a-z]{16}$")

    def test_custom_class_and_suffix(self):
        rule = self.make({"alphabet": ["vowels"], "length": 40, "suffix": ".v1"}, classes={"vowels": "aeiou"})
        self.assertRegex(gs.generate(rule), r"^[aeiou]{40}\.v1$")

    def test_strength_counts_only_random_characters(self):
        rule = self.make({"format": "very-long-fixed-text-{hex:32}"})
        self.assertEqual(round(gs.entropy_bits(rule)), 128)
        with self.assertRaises(gs.ConfigError):
            self.make({"format": "very-long-fixed-text-{hex:8}"})

    def test_constraints_ignore_literal_text(self):
        rule = self.make({"format": "ID1-{any:30}", "alphabet": ["lower", "digits"], "require": {"digits": 3}})
        for _ in range(100):
            self.assertGreaterEqual(sum(c.isdigit() for c in gs.generate(rule)[4:]), 3)

    def test_rejects_bad_shapes(self):
        bad = {
            "unknown class": {"format": "{emoji:40}"},
            "stray brace": {"format": "{hex:40}-{hex}"},
            "nothing random": {"format": "fixed"},
            "both": {"format": "{hex:40}", "length": 40},
            "any without alphabet": {"format": "{any:40}"},
            "start_with with format": {"format": "{hex:40}", "start_with": "digits"},
        }
        for label, rule in bad.items():
            with self.subTest(label), self.assertRaises(gs.ConfigError):
                self.make(rule)
        with self.assertRaises(gs.ConfigError):
            self.make({"alphabet": ["lower"], "length": 40}, classes={"lower": "ab"})

    def test_sample_previews_a_rule_without_touching_a_store(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(gs.main(["--sample", "api-key"]), 0)
        self.assertRegex(out.getvalue(), r"(?m)^[A-Za-z0-9]{32}$")


def populated(env="dev"):
    """Every secret already stored, with all the keys the config asks for."""
    out = {}
    for name, spec in gs.load_config(CONFIG)["secrets"].items():
        stored = name if "kubernetes" in spec else f"acme/{env}/{name}"
        out[stored] = {key: f"old-{key}" for key in [*spec.get("static", {}), *spec["keys"]]}
    return out


class TestStores(unittest.TestCase):
    def setUp(self):
        self.cfg = gs.load_config(CONFIG)

    def apply(self, runner, **kw):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            gs.apply(self.cfg, runner=runner, **kw)
        return out.getvalue()

    def test_values_travel_on_stdin_only_and_are_never_printed(self):
        runner = FakeRunner()
        output = self.apply(runner, target="aws", names=deployments.aws())
        written = runner.writes()
        self.assertEqual(len(written), 4)  # three app secrets and the Grafana login
        for cmd, stdin in written:
            payload = json.loads(stdin)
            values = payload.get("stringData", payload)
            for key, value in values.items():
                if key == "admin-user":
                    continue
                self.assertNotIn(value, " ".join(cmd))
                self.assertNotIn(value, output)

    def test_complete_secret_is_left_alone(self):
        runner = FakeRunner(existing=populated())
        output = self.apply(runner, target="aws", names=deployments.aws())
        self.assertEqual(runner.writes(), [])
        self.assertNotIn("old-", output)

    def test_only_missing_keys_are_added(self):
        existing = populated()
        name = "acme/dev/cloud-boot-app"
        del existing[name]["SPRING_SECURITY_USER_PASSWORD"]
        runner = FakeRunner(existing=existing)
        output = self.apply(runner, target="aws", names=deployments.aws())
        (cmd, stdin), = runner.writes()
        self.assertIn(name, cmd)
        written = json.loads(stdin)
        self.assertEqual(written["DATABASE_PASSWORD"], "old-DATABASE_PASSWORD", "existing values must survive")
        self.assertEqual(len(written["SPRING_SECURITY_USER_PASSWORD"]), 28)
        self.assertIn("added", output)
        self.assertNotIn(written["SPRING_SECURITY_USER_PASSWORD"], output)

    def test_rotate_overwrites_only_the_named_secret(self):
        runner = FakeRunner(existing=populated())
        self.apply(runner, target="aws", names=deployments.aws(), rotate=["audit-service"])
        (cmd, stdin), = runner.writes()
        self.assertIn("acme/dev/audit-service", cmd)
        self.assertNotEqual(json.loads(stdin)["AUDIT_SIGNING_KEY"], "old-AUDIT_SIGNING_KEY")

    def test_failed_lookup_stops_before_writing(self):
        runner = FakeRunner(fail="AccessDeniedException")
        with self.assertRaises(gs.StoreError):
            self.apply(runner, target="aws", names=deployments.aws())
        self.assertEqual(runner.writes(), [])

    def test_dry_run_runs_no_command(self):
        runner = FakeRunner()
        output = self.apply(runner, target="aws", names=deployments.aws(), dry_run=True)
        self.assertEqual(runner.calls, [])
        self.assertIn("DATABASE_PASSWORD", output)
        self.assertIn("bits", output)

    def test_unknown_names_are_rejected(self):
        with self.assertRaises(gs.ConfigError):
            self.apply(FakeRunner(), target="aws", names=deployments.aws(), only=["nope"])


class TestWiring(unittest.TestCase):
    def test_config_covers_every_synced_secret_key(self):
        import yaml
        wanted = {}
        text = (ROOT / "gitops-platform/fleet/apps/base/three-service-mesh/secrets.yaml").read_text()
        for doc in yaml.safe_load_all(text):
            for item in doc["spec"]["data"]:
                ref = item["remoteRef"]
                wanted.setdefault(ref["key"], set()).add(ref["property"])
        secrets = gs.load_config(CONFIG)["secrets"]
        for name, keys in wanted.items():
            self.assertEqual(set(secrets[name]["keys"]), keys, name)

    def test_every_overlay_reads_each_synced_secret_from_one_place(self):
        from test_aws_gitops import kustomize
        for overlay in ("local", "aws", "gcp"):
            synced = {d["metadata"]["name"]: d["spec"]["data"] for d in kustomize(overlay) if d["kind"] == "ExternalSecret"}
            keys = {item["secretKey"] for item in synced["cloud-boot-app-secrets"]}
            self.assertIn("SPRING_SECURITY_USER_PASSWORD", keys, overlay)
            for name, data in synced.items():
                if name != "gateway-tls":
                    self.assertEqual(len({item["remoteRef"]["key"] for item in data}), 1, f"{overlay} {name}")

    def test_no_hardcoded_secret_values_in_local_bootstrap(self):
        self.assertNotIn("bao kv put", (ROOT / "workspaces/local/main.tf").read_text())


if __name__ == "__main__":
    unittest.main()
