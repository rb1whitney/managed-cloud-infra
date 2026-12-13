# Operational Workflow Integration Guide

This guide maps the managed-cloud-infra infrastructure lifecycle to the required reference library. 

## The Operational Loop
Every Infrastructure-as-Code (IaC) operation must be grounded in the Reference Library.

| Phase | Action | Required Reference | Target Code/Module |
| :--- | :--- | :--- | :--- |
| **Provisioning** | Provision Cloud Cluster | `eks-node-lifecycle.md` | `modules/aws/` / `modules/gcp/` |
| **Bootstrap** | Deploy ArgoCD | `argocd-ha-setup.md` | `modules/common/kubernetes-addons/` |
| **GitOps** | Reconcile Ingress (Istio) | `istio-gateway-api.md` | `gitops-platform/` (via `enabledApps`) |
| **GitOps** | Secret Management (OpenBao) | `openbao-raft-storage.md` | `gitops-platform/` (via `enabledApps`) |
| **GitOps** | Observability (Grafana/Kiali)| `observability-stack.md` | `gitops-platform/` (via `enabledApps`) |
| **Security** | GKE Hardening | `gke-hardening.md` | `modules/gcp/compute-gke/` |
| **Security** | Pod Security | `pod-security.md` | `workspaces/common/psa/` |

## When to Consult Documentation

### 1. During Terraform Design (`plan`)
- **Action**: Before writing any new module, consult the domain's `references/` for hardening patterns.
- **Goal**: Ensure the module code mirrors the *Principle* defined in the reference.

### 2. When Provisioning Fails (`apply` error)
- **Action**: Consult `references/terraform-failure-analysis.md` for the domain.
- **Goal**: Follow the *Step-by-Step Resolution* immediately. If not listed, add the new failure scenario and resolution to the reference file.

### 3. During Auditing/Compliance
- **Action**: Run the `scripts/` provided in the skill directory.
- **Goal**: Confirm the deployed infrastructure aligns with the *Troubleshooting Protocols*.

## Workflow Enforcement
Specialist agents are strictly required to verify the implementation against these documents before proposing *any* `terraform apply`.
