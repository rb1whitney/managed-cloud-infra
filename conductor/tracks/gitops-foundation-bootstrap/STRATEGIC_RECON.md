# Strategic Reconnaissance Report: GitOps Foundation Bootstrap

**Status**: [REVIEW-READY] | **Investigator**: @swarm-scout

## 1. Architectural Topology (The Mental Map)
```mermaid
graph TD
    Terraform["Terraform (Managed Cloud Infra)"] --> K8s["EKS/GKE Cluster"]
    K8s --> Bootstrap["Bootstrap Script (New)"]
    Bootstrap --> ArgoCD["ArgoCD (GitOps)"]
    ArgoCD --> AppOfApps["App-of-Apps (root/ chart)"]
    AppOfApps --> L1["Layer 1: Core Infra (ESO, Cert-Manager, OpenBao)"]
    AppOfApps --> L2["Layer 2: Ingress (Traefik)"]
    AppOfApps --> L3["Layer 3: Apps (cloud-boot-app)"]
```

## 2. Blast Radius Analysis
- **Primary Impact**: 
    - `projects/managed-cloud-infra/bin/bootstrap.sh` (New)
    - `projects/managed-cloud-infra/sources/traefik/` (New)
    - `projects/managed-cloud-infra/sources/traefik-config/` (New)
    - `projects/managed-cloud-infra/root/` (New Helm Chart)
- **Secondary Impact**: 
    - `projects/managed-cloud-infra/compositions/` (Update to include GitOps module)
    - `projects/managed-cloud-infra/Taskfile.yml` (Update with bootstrap tasks)
- **Infrastructure Impact**: 
    - EKS/GKE cluster resources (Namespaces, RBAC, LoadBalancers)
    - IAM Roles for ArgoCD/ESO (IRSA/Workload Identity)

## 3. Systemic Risk Discovery
- **Risk 1**: **Provider Version Mismatch** - The bootstrap layer uses Helm templates; managed-cloud-infra uses Terraform. Coupling them might cause drift.
- **Risk 2**: **Circular Dependency** - ArgoCD managing its own infrastructure.
- **Risk 3**: **Credential Management** - Ensuring OpenBao/Vault unseal keys are handled securely within the Terraform workflow.

## 4. Operational Constraints & SLOs
- **Bootstrap Time**: Total deployment from zero to healthy ArgoCD < 15 minutes.
- **Availability**: GitOps components (ArgoCD) must have 99.9% availability for sync operations.
- **Cost**: Estimated additional Opex of ~$100/month for minimal HA setup.

## 5. Ground Truth Verification
- **Grep/AST Results**: `managed-cloud-infra` has basic EKS/GKE. The new bootstrap script uses `helm template` and `kubectl apply --server-side` for foundation setup.
- **Memory Recall**: `cloud-boot-app` requires Cert-Manager and External Secrets for production readiness.
