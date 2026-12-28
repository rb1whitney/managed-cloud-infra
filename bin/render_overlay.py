#!/usr/bin/env python3
"""Print the application manifests of one deployment.

    bin/render_overlay.py aws | kubectl apply -f -

Builds the overlay from the deployment output (tfvars) in a temporary folder, so no tracked file changes.
"""

import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import deployment

APPS = deployment.ROOT / "gitops-platform/fleet/apps"


def render(values):
    cloud = values["cloud"]
    with tempfile.TemporaryDirectory() as tmp:
        apps = Path(tmp) / "apps"
        shutil.copytree(APPS, apps)
        overlay = apps / "overlays/rendered"
        overlay.mkdir()
        # JSON is YAML too, and needs no extra package
        (overlay / "deployment.yaml").write_text(json.dumps({
            "apiVersion": "v1", "kind": "ConfigMap",
            "metadata": {"name": "deployment", "annotations": {"config.kubernetes.io/local-config": "true"}},
            "data": {key: deployment.text(value) for key, value in values.items()}}))
        (overlay / "kustomization.yaml").write_text(json.dumps({
            "apiVersion": "kustomize.config.k8s.io/v1beta1", "kind": "Kustomization",
            "resources": ["../../base/three-service-mesh", "deployment.yaml"],
            "components": [*(f"../../components/{name}" for name in values["app_components"]), f"../../clouds/{cloud}"]}))
        result = subprocess.run(["kubectl", "kustomize", str(overlay)], capture_output=True, text=True)
    if result.returncode:
        raise deployment.DeploymentError(f"kustomize failed: {result.stderr.strip()}")
    return result.stdout


def main(argv):
    if len(argv) != 1 or argv[0] not in deployment.CLOUDS:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        print(render(deployment.load(argv[0])), end="")
    except deployment.DeploymentError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
