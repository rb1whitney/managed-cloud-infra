"""Guards for the codified local cluster (workspaces/local-platform, workspaces/local)."""
from pathlib import Path
import re
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
PLATFORM = ROOT / "workspaces/local-platform"


CRED_KEY_RE = re.compile(
    r"password|passwd|token|signingkey|hash|secret|private.?key|api.?key|credential|auth",
    re.I,
)
CRED_REF_KEY_RE = re.compile(r"secretname|envfromsecret|existingsecret|secretref", re.I)
URL_CRED_RE = re.compile(r"://[^/\s:@]+:[^/\s@]+@")


def hcl_blocks(text, header_re):
    """Yield (name, body) for HCL blocks matching header_re ending at '{'."""
    for match in re.finditer(header_re, text):
        depth = 1
        i = match.end()
        while i < len(text) and depth > 0:
            if text[i] == "{":
                depth += 1
            elif text[i] == "}":
                depth -= 1
            i += 1
        yield match.group(1), text[match.end() : i - 1]


def yaml_files(directory):
    return sorted([*directory.glob("*.yaml"), *directory.glob("*.yml")])


def scalars(node, path=()):
    if isinstance(node, dict):
        for key, value in node.items():
            yield from scalars(value, (*path, str(key)))
    elif isinstance(node, list):
        for value in node:
            yield from scalars(value, path)
    else:
        yield path, node


class LocalPlatformTest(unittest.TestCase):
    def test_values_hold_no_credentials(self):
        files = yaml_files(PLATFORM / "values")
        self.assertTrue(files)
        for file in files:
            data = yaml.safe_load(file.read_text()) or {}
            for path, value in scalars(data):
                key = path[-1] if path else ""
                if value is None or isinstance(value, bool):
                    continue
                text = str(value)
                # Catch inline credentials in URLs regardless of key name.
                self.assertFalse(URL_CRED_RE.search(text), f"{file.name}: {'.'.join(path)}")
                if CRED_KEY_RE.search(key) and not CRED_REF_KEY_RE.search(key):
                    # Empty, or a $(name) reference filled in from a Secret (never echo value).
                    self.assertTrue(
                        bool(re.match(r"^(\$\(\w+\))?$", text)),
                        f"{file.name}: {'.'.join(path)}",
                    )

    def test_every_values_file_is_used(self):
        main = (PLATFORM / "main.tf").read_text()
        for file in yaml_files(PLATFORM / "values"):
            self.assertIn(file.name, main)

    def test_manifests_contain_no_secrets(self):
        for file in yaml_files(PLATFORM / "manifests"):
            for doc in yaml.safe_load_all(file.read_text()):
                if doc is None:
                    continue
                self.assertNotEqual(doc.get("kind"), "Secret", file.name)

    def test_postgres_cluster_team_label(self):
        doc = yaml.safe_load((PLATFORM / "manifests/postgres-cluster.yaml").read_text())
        self.assertEqual(doc["metadata"]["labels"]["team"], "acid")
        self.assertEqual(doc["metadata"]["labels"]["team"], doc["spec"]["teamId"])

    def test_argocd_apps_excluded_from_kustomization(self):
        self.assertTrue((PLATFORM / "manifests/argocd-apps.yaml").is_file())
        kustomization = yaml.safe_load((PLATFORM / "manifests/kustomization.yaml").read_text())
        self.assertNotIn("argocd-apps.yaml", kustomization.get("resources") or [])

    def test_kargo_vars_sensitive_no_default(self):
        variables = dict(
            hcl_blocks(
                (PLATFORM / "variables.tf").read_text(),
                r'variable\s+"([^"]+)"\s*\{',
            )
        )
        for name in ("kargo_admin_password_hash", "kargo_token_signing_key"):
            self.assertIn(name, variables)
            body = variables[name]
            self.assertRegex(body, r"sensitive\s*=\s*true", name)
            self.assertRegex(body, r"nullable\s*=\s*false", name)
            self.assertNotRegex(body, re.compile(r"^\s*default\s*=", re.M), name)

    def test_every_platform_release_prevents_destroy(self):
        releases = list(
            hcl_blocks(
                (PLATFORM / "main.tf").read_text(),
                r'resource\s+"helm_release"\s+"([^"]+)"\s*\{',
            )
        )
        self.assertTrue(releases)
        for name, body in releases:
            self.assertRegex(body, r"prevent_destroy\s*=\s*true", name)

    def test_node_exporter_flags_are_not_repeated(self):
        values = yaml.safe_load((PLATFORM / "values/victoria-metrics-k8s-stack.yaml").read_text())
        args = values["prometheus-node-exporter"].get("extraArgs") or []
        self.assertFalse([a for a in args if a.startswith(("--path.procfs", "--path.sysfs"))])

    def test_mesh_uses_istio_cni(self):
        main = (ROOT / "workspaces/local/main.tf").read_text()
        self.assertIn('resource "helm_release" "istio_cni"', main)
        self.assertRegex(main, r'name\s+= "pilot\.cni\.enabled"\s+value = "true"')

    def test_istio_chart_versions_agree(self):
        main = (ROOT / "workspaces/local/main.tf").read_text()
        script = (ROOT / "bin/fetch_istio_charts.sh").read_text()
        version = re.search(r'^VERSION="(.+)"$', script, re.M).group(1)
        self.assertIn(f".charts/istio-{version}", main)
        self.assertEqual(len(re.findall(rf'version\s+= "{re.escape(version)}"', main)), 4)


if __name__ == "__main__":
    unittest.main()
