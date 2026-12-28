#!/usr/bin/env python3
"""Create random secrets from the rules in config/secrets.json and store them.

Values are generated in memory, sent to the store on standard input, and never printed.
(--sample prints a throwaway example of a rule, which is stored nowhere.)

A rule describes a value either as `alphabet` plus `length`, or as a `format` such as
"app_{upper:4}-{any:28}", where each {class:count} block is random and the rest is literal.
`{any:n}` draws from `alphabet`. Built-in classes: lower, upper, letters, digits, hex,
symbols; add your own under "classes". Also: prefix, suffix, exclude, symbols, require,
start_with, max_repeat, extends.
A stored value is left alone unless its secret is named with --rotate. Keys newly added to the
config are added to an existing secret without changing the others.
"""

import argparse
import base64
import json
import math
import re
import secrets
import string
import subprocess
import sys
from pathlib import Path

DEFAULT_CONFIG = Path(__file__).resolve().parents[1] / "config/secrets.json"
PROJECT = "three-service-mesh"
CLASSES = {
    "lower": string.ascii_lowercase,
    "upper": string.ascii_uppercase,
    "letters": string.ascii_letters,
    "digits": string.digits,
    "hex": "0123456789abcdef",
    "symbols": "!#%*+-.:=?@^_~",
}
RULE_KEYS = {"description", "extends", "alphabet", "symbols", "length", "format", "require",
             "exclude", "prefix", "suffix", "start_with", "max_repeat"}
PLACEHOLDER = re.compile(r"\{([A-Za-z0-9_-]+):([0-9]+)\}")
MAX_ATTEMPTS = 10_000


class ConfigError(Exception):
    pass


class StoreError(Exception):
    pass


# --- rules engine ---

def resolve_rule(config, name, seen=()):
    """Return the rule with everything inherited through `extends` filled in."""
    if name in seen:
        raise ConfigError(f"rule '{name}' extends itself: {' -> '.join((*seen, name))}")
    try:
        rule = config["rules"][name]
    except KeyError:
        raise ConfigError(f"unknown rule '{name}'") from None
    unknown = set(rule) - RULE_KEYS
    if unknown:
        raise ConfigError(f"rule '{name}' has unknown settings: {', '.join(sorted(unknown))}")
    parent = resolve_rule(config, rule["extends"], (*seen, name)) if "extends" in rule else {}
    # a child that sets its own shape replaces the parent's: `length` and `format` do not mix
    for key, other in (("format", "length"), ("length", "format")):
        if key in rule:
            parent = {k: v for k, v in parent.items() if k != other}
    resolved = {**parent, **{k: v for k, v in rule.items() if k != "extends"}}
    if config.get("classes"):
        resolved["classes"] = config["classes"]
    return resolved


def characters(rule, cls):
    known = {**CLASSES, **rule.get("classes", {})}
    if cls not in known:
        raise ConfigError(f"unknown character class '{cls}'; use one of {', '.join(known)}")
    chars = rule.get("symbols", known["symbols"]) if cls == "symbols" else known[cls]
    return "".join(c for c in chars if c not in rule.get("exclude", ""))


def alphabet(rule):
    return "".join(dict.fromkeys("".join(characters(rule, c) for c in rule.get("alphabet", []))))


def segments(rule):
    """The value as a list of literal strings and (character pool, count) random blocks."""
    if "format" not in rule:
        return [(alphabet(rule), rule["length"])]
    parts, end = [], 0
    for match in PLACEHOLDER.finditer(rule["format"]):
        cls, count = match.group(1), int(match.group(2))
        parts.append(rule["format"][end:match.start()])
        parts.append((alphabet(rule) if cls == "any" else characters(rule, cls), count))
        end = match.end()
    parts.append(rule["format"][end:])
    if any("{" in p or "}" in p for p in parts if isinstance(p, str)):
        raise ConfigError(f"format '{rule['format']}' has a brace that is not a {{class:count}} block")
    return [p for p in parts if p != ""]


def blocks(rule):
    return [p for p in segments(rule) if isinstance(p, tuple)]


# Each entry turns one rule setting into a test the candidate must pass
CONSTRAINTS = {
    "require": lambda rule, want: lambda v: all(
        sum(c in characters(rule, cls) for c in v) >= count for cls, count in want.items()),
    "start_with": lambda rule, cls: lambda v: v[0] in characters(rule, cls),
    "max_repeat": lambda rule, limit: lambda v: not any(
        len(set(v[i:i + limit + 1])) == 1 for i in range(len(v) - limit)),
}


def entropy_bits(rule):
    """Strength of the random characters; literal text adds nothing."""
    return sum(count * math.log2(len(pool)) for pool, count in blocks(rule))


def generate(rule):
    """Draw whole candidates until one passes every constraint, which keeps the choice unbiased."""
    parts = segments(rule)
    tests = [build(rule, rule[key]) for key, build in CONSTRAINTS.items() if key in rule]
    for _ in range(MAX_ATTEMPTS):
        drawn = [p if isinstance(p, str) else "".join(secrets.choice(p[0]) for _ in range(p[1])) for p in parts]
        # constraints judge only what was drawn, not the fixed text around it
        random_part = "".join(d for d, p in zip(drawn, parts) if isinstance(p, tuple))
        if all(test(random_part) for test in tests):
            return rule.get("prefix", "") + "".join(drawn) + rule.get("suffix", "")
    raise ConfigError("no value satisfied the rule; loosen its constraints")


def validate(config):
    minimum = config.get("min_entropy_bits", 128)
    shadowed = set(config.get("classes", {})) & {*CLASSES, "any"}
    if shadowed:
        raise ConfigError(f"custom classes reuse built-in names: {', '.join(sorted(shadowed))}")
    for name in config["rules"]:
        rule = resolve_rule(config, name)
        if "format" in rule:
            if "length" in rule or "start_with" in rule:
                raise ConfigError(f"rule '{name}': with format, leave out length and start_with")
        elif not rule.get("alphabet") or not isinstance(rule.get("length"), int):
            raise ConfigError(f"rule '{name}' needs a format, or an alphabet and a whole-number length")
        random_blocks = blocks(rule)
        if not random_blocks or any(len(pool) < 2 or count < 1 for pool, count in random_blocks):
            raise ConfigError(f"rule '{name}': every random block needs a count and at least two characters")
        if entropy_bits(rule) < minimum:
            raise ConfigError(f"rule '{name}' gives {entropy_bits(rule):.0f} bits; minimum is {minimum}")
        pool = "".join(p for p, _ in random_blocks)
        total = sum(count for _, count in random_blocks)
        required = rule.get("require", {})
        if sum(required.values()) > total:
            raise ConfigError(f"rule '{name}' requires more characters than it draws")
        for cls in [*required, *([rule["start_with"]] if "start_with" in rule else [])]:
            if not set(characters(rule, cls)) & set(pool):
                raise ConfigError(f"rule '{name}' asks for '{cls}', which it never draws")
        if rule.get("max_repeat", 1) < 1:
            raise ConfigError(f"rule '{name}': max_repeat must be at least 1")
    for secret, spec in config["secrets"].items():
        for rule_name in spec["keys"].values():
            if rule_name not in config["rules"]:
                raise ConfigError(f"secret '{secret}' uses unknown rule '{rule_name}'")


def load_config(path):
    try:
        config = json.loads(Path(path).read_text())
        validate(config)
    except (OSError, json.JSONDecodeError, KeyError) as error:
        raise ConfigError(f"cannot use {path}: {error}") from None
    return config


# --- stores ---
# Each store offers read(secret), returning its current values or None, and write(secret, values, exists).

def parsed(secret, text):
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        # the text is the secret itself, so it must not appear in the error
        raise StoreError(f"{secret} does not hold a JSON object; fix or rotate it by hand") from None

def run(cmd, stdin=None):
    return subprocess.run(cmd, input=stdin, capture_output=True, text=True)


def checked(runner, cmd, stdin=None):
    result = runner(cmd, stdin)
    if result.returncode:
        raise StoreError(f"{' '.join(cmd[:4])} failed: {result.stderr.strip()}")
    return result.stdout


class Aws:
    """Secrets Manager. Terraform creates the empty secrets; this adds their values."""

    def __init__(self, runner, env, **_):
        self.runner, self.env = runner, env

    def name(self, secret):
        return f"{PROJECT}/{self.env}/{secret}"

    def read(self, secret):
        out = checked(self.runner, ["aws", "secretsmanager", "list-secret-version-ids",
                                    "--secret-id", self.name(secret), "--output", "json"])
        if not any("AWSCURRENT" in v.get("VersionStages", []) for v in json.loads(out).get("Versions", [])):
            return None
        return parsed(secret, checked(self.runner, [
            "aws", "secretsmanager", "get-secret-value", "--secret-id", self.name(secret),
            "--query", "SecretString", "--output", "text"]))

    def write(self, secret, values, exists):
        checked(self.runner, ["aws", "secretsmanager", "put-secret-value", "--secret-id", self.name(secret),
                              "--secret-string", "file:///dev/stdin", "--query", "Name", "--output", "text"],
                json.dumps(values))


class Gcp:
    """Secret Manager. The prefix is what modules/gcp/workload_roles.tf lets External Secrets read."""

    def __init__(self, runner, env, project, **_):
        if not project:
            raise ConfigError("--project is required for gcp")
        self.runner, self.env, self.project, self.known = runner, env, project, set()

    def name(self, secret):
        return f"{PROJECT}-{self.env}-{secret}"

    def read(self, secret):
        name = self.name(secret)
        listed = checked(self.runner, ["gcloud", "secrets", "list", f"--project={self.project}",
                                       f"--filter=name~/{name}$", "--format=value(name)"])
        if not listed.strip():
            return None
        self.known.add(secret)
        versions = checked(self.runner, ["gcloud", "secrets", "versions", "list", name, f"--project={self.project}",
                                         "--filter=state=enabled", "--format=value(name)"])
        if not versions.strip():
            return None
        return parsed(secret, checked(self.runner, ["gcloud", "secrets", "versions", "access", "latest",
                                                    f"--secret={name}", f"--project={self.project}"]))

    def write(self, secret, values, exists):
        name = self.name(secret)
        verb = ["versions", "add", name] if secret in self.known else ["create", name]
        checked(self.runner, ["gcloud", "secrets", *verb, f"--project={self.project}", "--data-file=-"],
                json.dumps(values))


class OpenBao:
    """The in-cluster dev-mode OpenBao used locally, reached through kubectl exec."""

    def __init__(self, runner, bao_token, **_):
        self.runner = runner
        self.prefix = ["kubectl", "exec", "-i", "-n", "openbao", "openbao-0", "--", "env",
                       "BAO_ADDR=http://127.0.0.1:8200", f"BAO_TOKEN={bao_token}", "bao", "kv"]

    def read(self, secret):
        result = self.runner([*self.prefix, "get", "-mount=kv", "-format=json", secret], None)
        if result.returncode == 0:
            return parsed(secret, result.stdout).get("data", {}).get("data") if result.stdout.strip() else None
        if "No value found" in result.stderr:
            return None
        raise StoreError(f"cannot read kv/{secret}: {result.stderr.strip()}")

    def write(self, secret, values, exists):
        checked(self.runner, [*self.prefix, "put", "-mount=kv", secret, "-"], json.dumps(values))


class Kubernetes:
    """Secrets that live only in the cluster, such as the Grafana login."""

    def __init__(self, runner, namespace):
        self.runner, self.namespace = runner, namespace

    def read(self, secret):
        out = checked(self.runner, ["kubectl", "get", "secret", secret, "-n", self.namespace,
                                    "--ignore-not-found", "-o", "json"])
        if not out.strip():
            return None
        return {k: base64.b64decode(v).decode() for k, v in parsed(secret, out).get("data", {}).items()}

    def write(self, secret, values, exists):
        manifest = {"apiVersion": "v1", "kind": "Secret", "type": "Opaque",
                    "metadata": {"name": secret, "namespace": self.namespace}, "stringData": values}
        if not exists:
            namespace = {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": self.namespace}}
            if not checked(self.runner, ["kubectl", "get", "namespace", self.namespace,
                                         "--ignore-not-found", "-o", "name"]).strip():
                checked(self.runner, ["kubectl", "create", "namespace", namespace["metadata"]["name"]])
        # create and replace, not apply: apply would copy the values into an annotation
        checked(self.runner, ["kubectl", "replace" if exists else "create", "-f", "-"], json.dumps(manifest))


STORES = {"aws": Aws, "gcp": Gcp, "local": OpenBao}


def apply(config, target, env="dev", project=None, only=None, rotate=None, dry_run=False,
          bao_token="root-dev-token", runner=run):
    known = config["secrets"]
    unknown = {*(only or []), *(rotate or [])} - set(known)
    if unknown:
        raise ConfigError(f"unknown secret: {', '.join(sorted(unknown))}")
    store = STORES[target](runner, env=env, project=project, bao_token=bao_token)

    plan = []
    for secret, spec in known.items():
        if only and secret not in only:
            continue
        rules = {key: resolve_rule(config, name) for key, name in spec["keys"].items()}
        backend = Kubernetes(runner, spec["kubernetes"]["namespace"]) if "kubernetes" in spec else store
        if dry_run:
            where = f"kubernetes/{backend.namespace}" if "kubernetes" in spec else target
            print(f"{secret} ({where})")
            for key, name in spec["keys"].items():
                length = sum(count for _, count in blocks(rules[key]))
                print(f"  {key}: rule {name}, {length} random characters, {entropy_bits(rules[key]):.0f} bits")
            continue
        # look everything up before writing anything, so a failed lookup changes nothing
        plan.append((secret, spec, rules, backend, backend.read(secret)))

    for secret, spec, rules, backend, current in plan:
        exists = current is not None
        rotating = exists and secret in (rotate or [])
        wanted = [*spec.get("static", {}), *spec["keys"]]
        missing = [k for k in wanted if k not in (current or {})]
        if exists and not rotating and not missing:
            print(f"kept     {secret} (already has a value)")
            continue
        fresh = {**spec.get("static", {}),
                 **{key: generate(rules[key]) for key in spec["keys"] if rotating or key in missing}}
        if exists and not rotating:
            # add what is new in the config and leave every stored value as it is
            values = {**current, **{k: v for k, v in fresh.items() if k in missing}}
            backend.write(secret, values, exists)
            print(f"added    {secret}: {', '.join(missing)}")
            continue
        backend.write(secret, fresh, exists)
        print(f"{'rotated' if exists else 'created'}  {secret}: {', '.join(spec['keys'])}")
        if rotating and "rotate_warning" in spec:
            print(f"         warning: {spec['rotate_warning']}")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("target", nargs="?", choices=sorted(STORES), help="where the application secrets are stored")
    parser.add_argument("--sample", metavar="RULE", help="print a throwaway example of a rule; stores nothing")
    parser.add_argument("--env", default="dev", help="environment in the AWS or GCP secret name (default: dev)")
    parser.add_argument("--project", help="GCP project ID")
    parser.add_argument("--only", action="append", metavar="SECRET", help="limit to this secret (repeatable)")
    parser.add_argument("--rotate", action="append", metavar="SECRET", help="replace this secret's value (repeatable)")
    parser.add_argument("--dry-run", action="store_true", help="show what would be generated; contact nothing")
    parser.add_argument("--config", default=DEFAULT_CONFIG, help="rules file (default: config/secrets.json)")
    args = parser.parse_args(argv)
    if not args.target and not args.sample:
        parser.error("give a target (aws, gcp, local) or --sample RULE")
    try:
        if args.sample:
            rule = resolve_rule(load_config(args.config), args.sample)
            print(generate(rule))
            print(f"example only, not stored: {entropy_bits(rule):.0f} bits", file=sys.stderr)
            return 0
        apply(load_config(args.config), args.target, env=args.env, project=args.project,
              only=args.only, rotate=args.rotate, dry_run=args.dry_run)
    except (ConfigError, StoreError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
