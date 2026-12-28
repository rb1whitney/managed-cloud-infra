"""Guards for a public repository: rendered cloud identifiers must never be committed.

A script once wrote real values into the overlays, and committing that
published a real GCP project ID and a live GKE endpoint IP.
"""
from pathlib import Path
import ipaddress
import re
import subprocess

import yaml

MCI_ROOT = Path(__file__).resolve().parents[1]

# AWS documentation account ID; the only 12-digit account allowed in tracked files.
DOC_ACCOUNT_ID = "111122223333"


def _tracked_text_files():
    out = subprocess.run(["git", "ls-files", "-z"], cwd=MCI_ROOT, capture_output=True, check=True).stdout
    for rel in out.decode().split("\0"):
        path = MCI_ROOT / rel
        if not rel or not path.is_file() or rel.startswith("graphify-out/"):
            continue
        try:
            yield rel, path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue


def test_overlays_commit_example_values_only():
    for cloud in ("aws", "gcp"):
        path = MCI_ROOT / "gitops-platform/fleet/apps/overlays" / cloud / "deployment.yaml"
        data = yaml.safe_load(path.read_text(encoding="utf-8"))["data"]
        assert data["secret_prefix"].startswith("example"), path
        assert data["registry"].startswith((f"{DOC_ACCOUNT_ID}.dkr.ecr.", "us-central1-docker.pkg.dev/example-project/")), path


def test_applicationset_takes_clusters_and_paths_from_argocd():
    text = (MCI_ROOT / "gitops-platform/fleet/clusters/three-service-mesh-applicationset.yaml").read_text(encoding="utf-8")
    spec = yaml.safe_load(text)["spec"]
    assert list(spec["generators"][0]) == ["clusters"]
    assert "https://" not in text


def test_no_real_account_ids_or_public_ips_tracked():
    offenders = []
    for rel, text in _tracked_text_files():
        for acct in re.findall(r"arn:aws:[a-z0-9-]+:[a-z0-9-]*:(\d{12}):", text):
            if acct != DOC_ACCOUNT_ID:
                offenders.append(f"{rel}: account {acct}")
        for host in re.findall(r"https?://(\d{1,3}(?:\.\d{1,3}){3})", text):
            ip = ipaddress.ip_address(host)
            if ip.is_global:
                offenders.append(f"{rel}: public endpoint {host}")
    assert not offenders, offenders


def test_no_personal_email_tracked():
    personal_domains = {"msn.com", "gmail.com", "outlook.com", "hotmail.com", "live.com", "yahoo.com", "icloud.com"}
    offenders = []
    for rel, text in _tracked_text_files():
        for domain in re.findall(r"[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+\.[A-Za-z]{2,})", text):
            if domain.lower() in personal_domains:
                offenders.append(f"{rel}: {domain}")
    assert not offenders, offenders
