#!/usr/bin/env python3
"""The names of one deployment, as Terraform reports them.

    bin/deployment.py aws              shell lines for eval: export CLUSTER_NAME=...
    bin/deployment.py gcp registry     one value

They come from the `deployment` output of workspaces/<cloud>, so from tfvars. DEPLOYMENT_FILE names a JSON file to read
instead. If ENV is set it must match, so a state left on another environment is not used by mistake.
"""

import json
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CLOUDS = ("aws", "gcp")


class DeploymentError(Exception):
    pass


def load(cloud):
    source = os.environ.get("DEPLOYMENT_FILE")
    if source:
        try:
            text = Path(source).read_text()
        except OSError as error:
            raise DeploymentError(f"cannot read DEPLOYMENT_FILE: {error}") from None
    else:
        source = f"the deployment output of workspaces/{cloud}"
        result = subprocess.run(["terraform", f"-chdir={ROOT / 'workspaces' / cloud}", "output", "-json", "deployment"],
                                capture_output=True, text=True)
        if result.returncode:
            raise DeploymentError(f"cannot read {source}; run terraform init and apply first:\n{result.stderr.strip()}")
        text = result.stdout
    try:
        values = json.loads(text)
    except json.JSONDecodeError as error:
        raise DeploymentError(f"{source} is not JSON: {error}") from None
    # The keys become shell variable names that scripts eval, so nothing else may get through
    if not isinstance(values, dict) or not all(re.fullmatch(r"[a-z][a-z0-9_]*", key) for key in values):
        raise DeploymentError(f"{source} is not a set of names")
    if not values.get("environment"):
        raise DeploymentError(f"{source} names no environment")
    if values.get("cloud") != cloud:
        raise DeploymentError(f"{source} describes {values.get('cloud')!r}, not {cloud!r}")
    expected = os.environ.get("ENV")
    if expected and expected != values["environment"]:
        raise DeploymentError(f"{source} is for {values['environment']!r}, but ENV is {expected!r}")
    return values


def text(value):
    return " ".join(value) if isinstance(value, list) else str(value)


def main(argv):
    if len(argv) not in (1, 2) or argv[0] not in CLOUDS:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        values = load(argv[0])
        if len(argv) == 2:
            if argv[1] not in values:
                raise DeploymentError(f"no {argv[1]!r}; use one of {', '.join(sorted(values))}")
            print(text(values[argv[1]]))
        else:
            for key, value in sorted(values.items()):
                print(f"export {key.upper()}={shlex.quote(text(value))}")
    except DeploymentError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
