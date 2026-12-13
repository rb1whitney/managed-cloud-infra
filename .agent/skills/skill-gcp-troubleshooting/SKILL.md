---
name: skill-gcp-troubleshooting
description: Field-tested GCP, GKE Autopilot, Istio, External Secrets, and Terraform troubleshooting skill for managed-cloud-infra.
---
# Skill: GCP & GKE Autopilot Troubleshooting (`skill-gcp-troubleshooting`)

## 1. Quick Triage Commands (Run First)
```bash
# Python cluster health check (Fleet Cloud Service Mesh, nodes, webhooks, ArgoCD, ESO, pods)
python3 .agent/skills/skill-gcp-troubleshooting/scripts/check_gke_cluster_health.py \
  --project <gcp_project_id> --kubeconfig ~/.kube/gke-dev.yaml

# Bash diagnostic readout
KUBECONFIG=~/.kube/gke-dev.yaml bash .agent/skills/skill-gcp-troubleshooting/scripts/diagnose_gke_mesh.sh <gcp_project_id>
```

## 2. Failure Routing Index

| Symptom / Error | Root Cause | Reference & Fix |
| :--- | :--- | :--- |
| `403 SERVICE_DISABLED` on `google_billing_budget` (`billingbudgets.googleapis.com`) | Terraform ADC lacks quota project override | `references/terraform-and-iam-pitfalls.md` |
| `"account_id" doesn't match regexp ^[a-z](?:[-a-z0-9]{4,28}[a-z0-9])$` | GCP SA `account_id` exceeds 30 chars | `references/terraform-and-iam-pitfalls.md` |
| `403` on Artifact Registry/KMS or `400 Identity Pool does not exist (svc.id.goog)` | Missing `depends_on` on APIs / `autopilot_cluster` | `references/terraform-and-iam-pitfalls.md` |
| `Unable to create private file [/etc/rancher/k3s/k3s.yaml]` / missing `gke-gcloud-auth-plugin` | `KUBECONFIG` points to root-owned on-prem k3s file | `references/gke-autopilot-and-istio.md` |
| `GKE Warden authz: namespace "kube-system" is managed` | `istio-cni` targeted `kube-system` on Autopilot | `references/gke-autopilot-and-istio.md` |
| `autogke-default-linux-capabilities` / `autogke-no-write-mode-hostpath` on `istio-cni` | Autopilot Warden blocks OSS `istio-cni` (`NET_ADMIN` + `hostPath`); causes `Init:Error` (`127.0.0.6:15002`) | `references/gke-autopilot-and-istio.md` |
| `istio-gateway` `ImagePullBackOff` on `docker.io/library/auto:latest` | Gateway pod created before `istiod` mutating webhook ready | `references/gke-autopilot-and-istio.md` |
| `503` on ASM Gateway or `AuthorizationPolicy` denies traffic | `AuthorizationPolicy` principals still use `cluster.local` instead of `<project>.svc.id.goog` | `references/gke-autopilot-and-istio.md` |
| `no endpoints available for service "external-secrets-webhook"` | `overlays/gcp` applied before ESO webhook ready | `references/eso-and-container-builds.md` |
| `Permission 'secretmanager.versions.access' denied` on `ExternalSecret` | Missing Secret Manager secrets or missing `iam.gke.io/gcp-service-account` KSA annotation | `references/eso-and-container-builds.md` |
| `podman build` `cannot allocate memory` on `COPY .` | Missing `.dockerignore` excluding `**/.terraform` provider binaries | `references/eso-and-container-builds.md` |
| `404 Cannot find metric` on `google_monitoring_alert_policy` | GCP Logging metric eventual consistency on fresh projects; re-run `plan && apply` | `references/terraform-and-iam-pitfalls.md` |
| `podman push` `unauthorized: authentication failed` | `gcloud auth print-access-token` 60-min OAuth token expired; re-login before push | `scripts/deploy_gcp_infra.sh` |
| `FailedScaleUp: GCE quota exceeded` (`SSD_TOTAL_GB` 250GB) | Free Trial caps Autopilot at 2 nodes (`100 GB` boot SSD each); use `values-gcp-staging.yaml` | `scripts/bootstrap_gcp_mesh.sh` |
| `Error deleting Network ... used by firewalls/gke-csm-*` | Cloud Service Mesh Traffic Director leaves `gke-csm-*` firewall rule; delete rule first | `scripts/teardown_gcp_all.sh` |
| `Error trying to delete bucket ... without force_destroy` | Versioned GCS state bucket still has `.tflock`/state versions; run `gcloud storage rm --recursive --all-versions` | `scripts/teardown_gcp_all.sh` |

## 3. References & Scripts
- `references/terraform-and-iam-pitfalls.md` — Bootstrap quota project, 30-char SA ID cap, Terraform `depends_on` graph ordering.
- `references/gke-autopilot-and-istio.md` — `KUBECONFIG` isolation, Autopilot Warden limits, OSS `istio-cni` vs GKE Cloud Service Mesh / GKE Standard, `istio-gateway` `auto` image race.
- `references/eso-and-container-builds.md` — ESO webhook ordering, Secret Manager seeding, Workload Identity KSA binding, `.dockerignore` `.terraform/` OOM prevention.
- `scripts/bootstrap_gcp_project.sh` — Codifies Step 1 (`gcp-bootstrap` + ADC quota-project billing override).
- `scripts/deploy_gcp_infra.sh` — Codifies Step 2a (`workspaces/gcp` init/plan/apply + fresh AR login + `:v0.1.0` image push).
- `scripts/bootstrap_gcp_mesh.sh` — Codifies Step 2b (isolated kubeconfig, Secret Manager seeding, ArgoCD + `asm-managed` wait, ESO WI binding, overlay apply).
- `scripts/teardown_gcp_all.sh` — Codifies Step 4 (`pre_destroy_gcp.sh`, `workspaces/gcp` destroy, `gke-csm-*` firewall cleanup, `--full` bucket/project purge).
- `scripts/check_gke_cluster_health.py` — Python read-only health check (Fleet `servicemesh`, nodes, ASM webhooks, ArgoCD, ESO, pods).
- `scripts/diagnose_gke_mesh.sh` — Read-only GKE + ArgoCD + Istio + ESO + Secret Manager health probe.
