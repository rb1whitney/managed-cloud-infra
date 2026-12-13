"""Guards for a public repository: rendered cloud identifiers must never be committed.

bin/render_cloud_overlays.sh rewrites overlays in place; committing its output once
already published a real GCP project ID and a live GKE endpoint IP.
"""
from pathlib import Path
import ipaddress
import re
import subprocess

import yaml

MCI_ROOT = Path(__file__).resolve().parents[1]

GCP_OVERLAYS = ["gitops-platform/fleet/apps/overlays/gcp", "gitops-platform/fleet/apps/overlays/gcp-staging"]
AWS_OVERLAYS = ["gitops-platform/fleet/apps/overlays/aws", "gitops-platform/fleet/apps/overlays/aws-staging"]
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


def test_gcp_overlays_use_project_placeholder():
    for overlay in GCP_OVERLAYS:
        for name in ("kustomization.yaml", "cluster-secret-store.yaml"):
            text = (MCI_ROOT / overlay / name).read_text(encoding="utf-8")
            assert "GCP_PROJECT_ID" in text, f"{overlay}/{name} lost its GCP_PROJECT_ID placeholder"
            store = yaml.safe_load(text) if name == "cluster-secret-store.yaml" else None
            if store:
                assert store["spec"]["provider"]["gcpsm"]["projectID"] == "GCP_PROJECT_ID"


def test_aws_overlays_use_account_placeholder():
    for overlay in AWS_OVERLAYS:
        text = (MCI_ROOT / overlay / "kustomization.yaml").read_text(encoding="utf-8")
        assert "AWS_ACCOUNT_ID.dkr.ecr." in text
        assert not re.search(r"\b\d{12}\.dkr\.ecr\.", text)


def test_applicationset_cluster_endpoints_are_placeholders():
    appset = yaml.safe_load(
        (MCI_ROOT / "gitops-platform/fleet/clusters/three-service-mesh-applicationset.yaml").read_text(encoding="utf-8")
    )
    clusters = {e["env"]: e["cluster"] for e in appset["spec"]["generators"][0]["list"]["elements"]}
    assert clusters == {"aws": "https://EKS_CLUSTER_ENDPOINT", "gcp": "https://GKE_CLUSTER_ENDPOINT"}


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
