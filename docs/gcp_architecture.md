# GCP Architecture: Portable 3-Service Istio Mesh & GitOps Platform

## 1. Executive Overview & Design Principles
This document specifies the end-to-end Google Cloud architecture for `managed-cloud-infra`: a portable, zero-trust Kubernetes platform running three mixed-language microservices (`edge-gateway` in Go, `cloud-boot-app` in Java/Spring Boot, and `audit-service` in Python) behind Istio `STRICT` mTLS, External Secrets Operator (ESO), ArgoCD, and Crossplane v2.

The architecture follows four core principles:
1. **Two-Tier IaC Separation**: `workspaces/gcp-bootstrap` owns permanent project identity, billing safeguards, and remote state; `workspaces/gcp` owns ephemeral dev/prod infrastructure that can be cleanly destroyed between sessions.
2. **Keyless Identity Everywhere**: Developers impersonate `terraform-deployer` via short-lived OAuth tokens (`roles/iam.serviceAccountTokenCreator`), and Kubernetes pods authenticate to GCP Secret Manager via GKE Workload Identity — zero static JSON keys.
3. **Cloud-Agnostic Workload Base**: `gitops-platform/fleet/apps/base/three-service-mesh/` contains zero GCP-specific config; `overlays/gcp/` swaps only Artifact Registry URLs and `ClusterSecretStore/gcp-secret-manager`.
4. **Trial-Credit Cost Control**: Leverages GKE Autopilot's free cluster management waiver, `small` T-shirt sizing (`1` replica), and Cloud Logging probe exclusion filters to stay well within a `$300` Free Trial budget.

---

## 2. End-to-End Architecture & Traffic Flows

```mermaid
flowchart TD
    Dev["Developer Workstation (ADC)"] -->|"Keyless Impersonation"| TF["terraform-deployer SA"]
    TF -->|"Stores State"| GCS["GCS State Bucket (Versioned)"]
    TF -->|"Provisions"| GCP["GCP Project: three-service-mesh-dev-<hex>"]

    subgraph Network["Custom VPC (Private Nodes + Cloud NAT)"]
        NAT["Cloud Router + Cloud NAT (ERRORS_ONLY Logs)"]
        Sub["Subnet 10.10.0.0/24 + Flow Logs\nPods: 10.100.0.0/16 | Services: 10.101.0.0/16"]
    end

    subgraph GKE["GKE Autopilot (Private Nodes, Workload Identity)"]
        IGW["istio-gateway (Envoy LB)"] -->|"STRICT mTLS"| Edge["edge-gateway (Go :8080)"]
        Edge -->|"STRICT mTLS (GET)"| Boot["cloud-boot-app (Java :8090)"]
        Edge -->|"STRICT mTLS (POST no-retry)"| Audit["audit-service (Python :8000)"]
        Argo["ArgoCD"] -->|"Sync-Waves (-50..0)"| Mesh["Istio CNI + istiod + ESO + Crossplane v2"]
        ESO["External Secrets Operator"] -->|"Pod Workload Identity"| SM["GCP Secret Manager"]
    end

    Internet["Client Traffic"] --> IGW
    Sub --> GKE
    IstioLogs["Envoy JSON Logs"] -->|"Drop /healthz, /readyz"| CloudLog["Cloud Logging + Log Metrics + Alerts"]
```

---

## 3. Layer 1: Bootstrap & Identity (`workspaces/gcp-bootstrap`)
Executed once with personal GCP credentials (`gcloud auth application-default login`):

| Resource | Purpose | Configuration |
| :--- | :--- | :--- |
| `google_project.dev` | Isolated dev project | `three-service-mesh-dev-<6-hex>`, `auto_create_network = false`, linked to Free Trial billing |
| `google_project_service.bootstrap` | Bootstrap APIs | `cloudresourcemanager`, `serviceusage`, `iam`, `billingbudgets`, `storage` |
| `google_billing_budget.dev` | Spend guardrails | `$50/mo` default threshold with alerts at `25%`, `50%`, and `100%` |
| `google_storage_bucket.tfstate` | Remote Terraform state | `us-central1`, `uniform_bucket_level_access = true`, `public_access_prevention = "enforced"`, versioning + keep-5 lifecycle |
| `google_service_account.terraform_deployer` | Least-privilege deployer | Scoped `storage.objectAdmin` on state bucket + project roles (`compute.networkAdmin`, `compute.securityAdmin`, `container.admin`, `artifactregistry.admin`, `cloudkms.admin`, `gkehub.admin`, `iam.serviceAccountAdmin`, `serviceusage.serviceUsageAdmin`, `logging.configWriter`, `monitoring.editor`, `binaryauthorization.policyEditor`, `cloudsql.admin`, `servicenetworking.networksAdmin`, `storage.admin`) + conditional `resourcemanager.projectIamAdmin` (`delegated-workload-roles-only` `hasOnly` allowlist of 10 least-privilege workload/node roles) |
| `google_service_account_iam_member.developer_impersonation` | Time-bound keyless auth | Grants `roles/iam.serviceAccountTokenCreator` to developer email with IAM condition `request.time < timestamp(var.impersonation_expiry_rfc3339)` (default `2027-01-01T00:00:00Z`) |
| `google_service_account_iam_member.ci_wif_impersonation` | Optional CI WIF auth | Grants `roles/iam.workloadIdentityUser` to `var.ci_wif_principal` when set |

### 3.1 Future-Proofing: TFE / TFC Dynamic Provider Credentials (GCP WIF)
To graduate from local ADC impersonation to CI/CD in Terraform Enterprise (TFE) or Terraform Cloud (TFC) with zero static JSON keys, use **Dynamic Provider Credentials (DPC)** via OIDC Workload Identity Federation:
1. **OIDC Exchange**: At run start, TFE signs a short-lived OIDC JWT (`https://<TFE_HOSTNAME>`). With `TFC_GCP_PROVIDER_AUTH=true`, the `google` provider exchanges the JWT with GCP STS against a Workload Identity Pool (`tfe-workload-pool`) and OIDC Provider (`tfe-oidc-provider`) to mint a federated token impersonating `tfe-deployer` (`roles/iam.workloadIdentityUser`).
2. **Bootstrap WIF Resources**: Provision `google_iam_workload_identity_pool`, `google_iam_workload_identity_pool_provider` (CEL condition `assertion.sub.startsWith('organization:<ORG>:')`, `allowed_audiences = ["gcp.workload.identity"]`, mapping `terraform_workspace_name`, `terraform_project_name`, `terraform_run_phase`), and `google_service_account_iam_member`.
3. **TFE Workspace Env Vars (`category = env`)**:
   - `TFC_GCP_PROVIDER_AUTH = "true"`
   - `TFC_GCP_WORKLOAD_POOL_PROVIDER_NAME = <provider.name>`
   - `TFC_GCP_WORKLOAD_SERVICE_ACCOUNT_EMAIL = <tfe-deployer.email>`
   - Optional: `TFC_GCP_WORKLOAD_IDENTITY_AUDIENCE` if using a custom audience.
4. **Least-Privilege Scoping**:
   - **Single Workspace**: `principalSet://iam.googleapis.com/<pool>/attribute.terraform_workspace_name/<workspace>`
   - **TFE Project**: `principalSet://iam.googleapis.com/<pool>/attribute.terraform_project_name/<project>`
   - **Run Phase Split (Plan Read-Only / Apply Admin)**: `principalSet://iam.googleapis.com/<pool>/attribute.terraform_run_phase/apply`

---

## 4. Layer 2: Cloud Foundation (`workspaces/gcp`, `compositions/gcp`, `modules/gcp`)

### 4.1 APIs & Service Identities (`modules/gcp/apis.tf`)
Enables `compute`, `container`, `cloudkms`, `artifactregistry`, `secretmanager`, `binaryauthorization`, `gkehub`, `mesh`, `cloudasset`, `iam`, `logging`, and `monitoring`, and provisions `google_project_service_identity.container` (`container.googleapis.com`) before KMS IAM bindings execute.

### 4.2 Networking (`modules/gcp/vpc.tf`)
- **VPC & Subnet**: Custom VPC (`auto_create_subnetworks = false`) with regional subnet `10.20.0.0/24` (`modules/gcp/variables.tf` and `workspaces/gcp/envs/dev.tfvars`; `workspaces/gcp/variables.tf` defaults to `10.10.0.0/24` if unoverridden), `private_ip_google_access = true`, and VPC Flow Logs (`INTERVAL_5_SEC`, `0.05` sampling in dev / `0.5` in prod to control logging spend, `INCLUDE_ALL_METADATA`).
- **Secondary Ranges**: `gke-pods` (`10.100.0.0/16`) and `gke-services` (`10.101.0.0/16`).
- **Cloud NAT**: `AUTO_ONLY` IP allocation, `enable_dynamic_port_allocation = true`, `min_ports_per_vm = 64`, and `ERRORS_ONLY` NAT logging (`log_config.filter = "ERRORS_ONLY"`) to prevent SNAT exhaustion while controlling logging ingestion cost.
- **Default-Deny Egress & Dataplane V2 (`NetworkPolicy`)**: Priority `65534` `deny_all_egress` rule (`0.0.0.0/0`, `INCLUDE_ALL_METADATA` logging) paired with explicit allows for internal VPC CIDRs (`1000`), Private Google APIs `199.36.153.8/30` and `199.36.153.4/30` (`1010`), and metadata server `169.254.169.254/32` (`1020`). GKE Autopilot enforces Kubernetes `NetworkPolicy` natively via Dataplane V2 (`ADVANCED_DATAPATH`, Cilium), so namespace-scoped policies remain authoritative where Autopilot-managed node tags/SAs prevent tag-targeted VPC firewall rules.

#### Network Connectivity Matrix (GKE Control Plane Access)
| Mode | `enable_private_endpoint` | `master_authorized_cidrs` | Reachability |
| :--- | :--- | :--- | :--- |
| **Dev (Default)** | `false` | Operator/CI `/32` CIDR + `10.0.0.0/8` | Direct `kubectl` & Terraform from authorized IP; blocked for all other public IPs |
| **Hardened Prod** | `true` | `10.0.0.0/8` only | Accessible solely via VPC Bastion / IAP tunnel or Cloud VPN |

### 4.3 GKE Autopilot Hardening, KMS & Fleet (`modules/gcp/main.tf`, `vpc.tf`, `fleet.tf`)
- **Minimal Node Service Account**: Replaces the default Compute Engine service account (`roles/editor`) with dedicated `google_service_account.gke_nodes` (`<project<=12>-<env<=6>-gke-node`) bound to 5 minimal roles (`roles/logging.logWriter`, `roles/monitoring.metricWriter`, `roles/monitoring.viewer`, `roles/stackdriver.resourceMetadata.writer`, `roles/artifactregistry.reader`). Wired via `node_config.service_account` (Autopilot rejects `cluster_autoscaling.auto_provisioning_defaults.service_account` on `UpdateCluster` with HTTP 400).
- **Security Posture Scanning**: `security_posture_config` enables `mode = "BASIC"` and `vulnerability_mode = "VULNERABILITY_BASIC"` for built-in workload configuration and CVE scanning.
- **GKE Autopilot Core**: Private worker nodes (`enable_private_nodes = true`), `REGULAR` release channel, parameterized `master_authorized_networks_config` (`var.master_authorized_cidrs`), `deletion_protection` (default `true`; set `false` only for ephemeral dev), and `issue_client_certificate = false`.
- **Binary Authorization**: Cluster enforces `PROJECT_SINGLETON_POLICY_ENFORCE`. When `enable_temporal_binauthz_allowlist = true`, `modules/gcp/temporal.tf` deploys `google_binary_authorization_policy.temporal_allowlist` with `default_admission_rule.evaluation_mode = "ALWAYS_DENY"` (`ENFORCED_BLOCK_AND_AUDIT_LOG`) and a 12-pattern registry allowlist covering GKE/GMP/CSM (`gke.gcr.io/*`, `gcr.io/gke-release/*`, `us-docker.pkg.dev/gke-release/*`, `${var.region}-artifactregistry.gcr.io/gke-release/*`), regional Artifact Registry apps, `docker.io/temporalio/*`, `docker.io/bitnami/*`, `docker.io/library/postgres`, `docker.io/library/postgres:*`, `docker.io/aquasec/*`, `ghcr.io/aquasecurity/*`, and `registry.k8s.io/*`.
- **Cloud KMS Isolation**: Dedicated `gke-key` (bound to `container-engine-robot` service identity for etcd `database_encryption`) and separate `openbao-key` (`rotation_period = 7776000s`).
- **Fleet & Managed Cloud Service Mesh**: Registers cluster in `google_gke_hub_membership` (`ConfigManagement` omitted so ArgoCD remains the single GitOps engine) and enables `google_gke_hub_feature.mesh` (`servicemesh`, `MANAGEMENT_AUTOMATIC` -> `asm-managed` via Traffic Director).

### 4.4 Artifact Registry & Workload Identity (`modules/gcp/artifact_registry.tf`, `workload_roles.tf`)
- **Artifact Registry**: Regional `DOCKER` repository (`three-service-mesh-dev-apps`) with `immutable_tags = true` and a keep-10 `cleanup_policies` rule.
- **Workload Identity** (30-char GCP SA `account_id` cap; `depends_on = [google_container_cluster.autopilot_cluster]` ensures `svc.id.goog` pool exists first):
  - `<project>-eso-wi` GSA bound to `external-secrets/external-secrets` KSA with `roles/secretmanager.secretAccessor` scoped by IAM condition `resource.name.startsWith("projects/${var.project_id}/secrets/${var.project_name}-${var.environment}-")`.
  - `<project>-openbao-wi` GSA bound to `openbao/openbao` KSA with `roles/cloudkms.cryptoKeyEncrypterDecrypter` on `openbao-key`.
  - `<project>-trivy-wi` GSA bound to `trivy-system/trivy-operator` KSA with `roles/artifactregistry.reader` on the regional apps repository (zero paid Artifact Analysis).
  - Opt-in Temporal Workload Identity GSAs (created only when respective toggles are `true`): `temp-srv-wi` (`temporal/temporal-server`, `roles/cloudsql.client`) and `temp-wrk-wi` (`temporal/temporal-worker`, `roles/storage.objectUser` on the artifacts bucket).
- **Provider Ordering**: `google_artifact_registry_repository.apps` and `google_kms_key_ring.gke` declare `depends_on = [google_project_service.required]` to prevent `SERVICE_DISABLED` race conditions on fresh projects.

---

## 5. Layer 3: Platform, Service Mesh & Secrets (`gitops-platform/`)

### 5.1 ArgoCD Sync-Wave Ordering (`gitops-platform/values.yaml`)
| Wave | Component | Purpose |
| :--- | :--- | :--- |
| `-50` | `istio-base` (`1.30.8`) | Istio CRDs |
| `-45` | `istio-cni` (`1.30.8`) | Required for GKE Autopilot (`namespace: istio-system`, `global.platform: gke`, `cniBinDir: /home/kubernetes/bin`; replaces privileged `istio-init`) |
| `-40` | `istiod` (`1.30.8`) | Control plane (`pilot.cni.enabled: true`, JSON access logs, `holdApplicationUntilProxyStarts: true`) |
| `-35` | `crossplane` (`2.3.1`) | Crossplane v2 control plane |
| `-30` | `istio-gateway` (`1.30.8`) | Envoy ingress (`labels.istio: gateway`, `LoadBalancer`) |
| `-26` | `gatekeeper` (`3.18.2`) | OPA Gatekeeper admission policies |
| `-25` | `external-secrets` (`2.5.0`) | Syncs GCP Secret Manager secrets into K8s `Secret`s |
| `-20` | `openbao` (`0.28.3`) | Optional self-hosted Vault-compatible store |

### 5.2 Zero-Trust Mesh & Secrets (`base/three-service-mesh/`, `overlays/gcp/`)
- **mTLS & RBAC** (`istio-mesh.yaml`, `overlays/gcp/`, `overlays/gcp-staging/`): Namespace `istio.io/rev: asm-managed` + `default-strict-mtls` (`STRICT`), `default-deny-all` `AuthorizationPolicy`, and explicit `ALLOW` rules using GKE Workload Identity SPIFFE principals (`<project_id>.svc.id.goog/ns/<ns>/sa/<sa>` instead of `cluster.local`):
  - `istio-gateway` SA -> `edge-gateway` (`/api/overview`, `/api/events`, `/healthz`)
  - `edge-gateway` SA -> `cloud-boot-app` (`/cloud-boot-app/*`)
  - `edge-gateway` + `cloud-boot-app` SAs -> `audit-service` (`/events`, `/healthz`, `/readyz`)
  - `monitoring` / `victoria-metrics-k8s-stack` -> `/metrics`
- **Route Safety**: `VirtualService` splits `POST /api/events` (`retries.attempts: 0` to prevent duplicate writes) from `GET /api/overview` & `/healthz` (`retries.attempts: 2`, `perTryTimeout: 2s`).
- **Secrets**: `Namespace` (`sync-wave: -2`) and `ExternalSecret`s (`sync-wave: -1`) sync before Deployments. `overlays/gcp/` patches `secretStoreRef.name` to `gcp-secret-manager` (using pod Workload Identity ADC).

### 5.3 On-Prem (`k3s`) to GKE Autopilot Migration Caveats
Moving from local `k3s` to managed GKE Autopilot introduces five operational constraints enforced by platform architecture:
1. **Managed Namespace Warden (`kube-system`)**: GKE Autopilot blocks ArgoCD/Helm mutations inside `kube-system` (`managed-namespaces-limitation`). `istio-cni` must deploy into `istio-system`, never `kube-system`.
2. **Webhook & CRD Ordering**: `istio-gateway` uses `image: auto`, which requires `istiod`'s mutating webhook to be `Running` before pod creation (otherwise `docker.io/library/auto:latest` fails with `ImagePullBackOff`). Similarly, `overlays/gcp` `ClusterSecretStore`/`ExternalSecret` manifests require `external-secrets-webhook` endpoints before `kubectl apply -k`.
3. **Polyglot Build Context Hygiene**: Repositories containing Terraform `.terraform/` provider caches (`terraform-provider-aws` etc.) must include `**/.terraform` in `.dockerignore` to prevent `podman`/`docker` `COPY .` OOM failures.
4. **Multi-Cluster `KUBECONFIG` Isolation**: Keep GKE credentials in `~/.kube/gke-dev.yaml` (with `gke-gcloud-auth-plugin`) isolated from root-owned on-prem `/etc/rancher/k3s/k3s.yaml`.
5. **ADC Quota Project on Billing APIs**: `workspaces/gcp-bootstrap` `google_billing_budget` requires `USER_PROJECT_OVERRIDE=true GOOGLE_BILLING_PROJECT=<project_id>` when using local OAuth ADC credentials.

### 5.4 Internal Cluster Topology & Disabled Addon Replacements
Live cluster extraction (`skill-code-map` `k8s_graphify_extract.py` + `semantic_query.py`) confirms the internal GKE Autopilot runtime chain:
- **Traffic & Compute Chain**: `VirtualService/edge-gateway` `--mesh-routes-to-->` `Service/edge-gateway` `--selects-->` `Deployment` `--manages-->` `ReplicaSet` `--manages-->` `2` HA `Pod`s (`PodDisruptionBudget` `minAvailable: 1`).
- **Dataplane V2 (Cilium) CNI**: Every `Pod` `--manages-->` a `cilium.io/CiliumEndpoint` object; GKE Autopilot enforces Cilium Dataplane V2 underneath Cloud Service Mesh (`asm-managed`).
- **Identity & Secret Isolation**: Each microservice binds to its dedicated `ServiceAccount` and references only its own ESO-synced `Secret` (`NEVER_LIST` redacted in graph extraction).

In `gitops-platform/values-gcp-staging.yaml`, GCP Free Trial's `250 GB` `SSD_TOTAL_GB` quota in `us-central1` caps Autopilot at **2 nodes** (`~100 GB` boot SSD each). Optional in-cluster addons are disabled on Free Trial staging and replaced by GCP-native or external controls:

| Disabled In-Cluster Addon | Why Disabled on GCP Staging | How the Capability Is Covered |
| :--- | :--- | :--- |
| `istio-base`, `istio-cni`, `istiod` | Autopilot Warden blocks `NET_ADMIN` + writable `hostPath` | **Google Cloud Service Mesh (`asm-managed`)** + **GKE Dataplane V2 (Cilium)** |
| `openbao` | `10 GB` SSD PVC + HA Raft pods consume scarce 2-node SSD/CPU | **GCP Secret Manager** + **External Secrets Operator** (Workload Identity) |
| `alloy`, `prometheus`, `jaeger`, `grafana` | Not yet adapted to the managed mesh | **Cloud Logging + Cloud Monitoring** (`modules/gcp/telemetry.tf` metrics, alerts, dashboard) |
| `gatekeeper` | Multi-pod webhook overhead; overlaps Autopilot guardrails | **GKE Autopilot Warden** + **Binary Authorization** (`PROJECT_SINGLETON_POLICY_ENFORCE`) |
| `kiali` | UI pod overhead | **Cloud Service Mesh Fleet Console** + `skill-code-map` live K8s graph (`unified-graph.json`) |
| `crossplane` | Controller CPU overhead after provisioning | **Terraform (`workspaces/gcp`) + Kustomize (`overlays/gcp-staging`)** |

---

## 6. Layer 4: Workloads, T-Shirt Sizing & Crossplane v2
- **Microservices**:
  - `edge-gateway` (Go `:8080`): Concurrent `/api/overview` fan-out (`sync.WaitGroup`), HTTP server timeouts, `SIGTERM` graceful shutdown, `/metrics`.
  - `cloud-boot-app` (Java/Spring Boot `:8090`): Distroless non-root (`10001`), `readOnlyRootFilesystem: true` with `emptyDir` (`sizeLimit: 128Mi`) for `/tmp` and logs.
  - `audit-service` (Python `:8000`): Bounded `ThreadingHTTPServer`, `SIGTERM` shutdown, strict `Content-Length` validation (`400`/`411`/`413`), full HMAC-SHA256 signing via `AUDIT_SIGNING_KEY`.
- **Pod Hardening**: `automountServiceAccountToken: false` on all ServiceAccounts and Pods, `runAsNonRoot: true`, `seccompProfile: RuntimeDefault`, `capabilities.drop: ["ALL"]`.
- **T-Shirt Sizing** (`gitops-platform/fleet/apps/components/sizes/`):
  - `small`: `1` replica per service
  - `medium`: `2` replicas + `PodDisruptionBudget` (`minAvailable: 1`)
  - `large`: `3` replicas + `PodDisruptionBudget` (`minAvailable: 2`) + `HPA` (`3–10` @ `70%` CPU)
- **Crossplane v2 Boundary** (`crossplane/`): `XThreeServiceMesh` XRD + Pipeline Mode `Composition` (`composition-gcp.yaml`) uses in-cluster `provider-kubernetes` SA (no external cloud key needed) to reconcile `ThreeServiceMesh` Claims into ArgoCD `overlays/gcp` + `crossplane-mesh-profile`, leaving VPC/GKE/KMS/AR in Terraform.
- **Secret Seeding (No Chicken-and-Egg)**: `Secret Manager` secret values (`edge-gateway`, `cloud-boot-app`, `audit-service`) are seeded via `gcloud secrets create` / CI prior to Wave `0`, while ESO (`Wave -25`) syncs them into K8s `Secret`s at `Wave -1`.
- **Autopilot & Gatekeeper Note**: OPA Gatekeeper (`Wave -26`) enforces (`deny`) `K8sRequiredNonRoot` in `cloud-boot-app`; this has not been run on GKE since the change. It only validates and mutates nothing, so it should not conflict with GKE Autopilot's admission guardrails.

---

## 7. Layer 5: Telemetry, Observability & Cost Breakdown (`modules/gcp/telemetry.tf`)
- **Log Exclusion**: `google_logging_project_exclusion.drop_health_probes` drops `/healthz`, `/readyz`, and `kube-probe` logs before ingestion (`50 GiB/mo` free tier).
- **Log-Based Metrics**: `istio_5xx_errors`, `eso_sync_failures`, `k8s_oom_events`.
- **Alerting & Dashboard**: `google_monitoring_alert_policy` (`istio_5xx_errors > 5/min`) and `google_monitoring_dashboard` (`Mesh & Autopilot Overview`).

| Component | Active Monthly Est. | Idle After `pre_destroy_gcp.sh` + `terraform destroy` |
| :--- | :--- | :--- |
| GKE Autopilot Control Plane | `$0` (1st cluster waived) | `$0` |
| GKE Autopilot Pods (Core: 3 svcs + Istio + ESO + ArgoCD) | `~$25–35/mo` | `$0` |
| GKE Autopilot Pods (Full Addons: +Crossplane, Gatekeeper) | `~$60–90/mo` | `$0` |
| Cloud NAT | `~$32.85/mo` + data | `$0` |
| Istio `LoadBalancer` (L4 NLB) | `~$18/mo` | `$0` |
| `gcp-bootstrap` (GCS + KMS) | `< $0.10/mo` | `< $0.10/mo` |

### 7.1 Cloud Asset Inventory & Full-Stack Topology (`cloudasset.googleapis.com`)
`modules/gcp/apis.tf` permanently enables `cloudasset.googleapis.com` across all GCP environments so `skill-code-map`'s `gcp_catalog.py` can extract a zero-agent, secret-redacted inventory (`gcloud asset list --content-type=resource` + `search-all-iam-policies`) and merge it with live Kubernetes and Terraform AST graphs (`unified-graph.json` -> `gcp-unified-graph.json`, `3,664` nodes and `2,885` edges):
- **Standard vs SCC Premium CAI**: `--content-type=relationship` requires Security Command Center (SCC) Premium; `gcp_catalog.py` therefore uses `--content-type=resource` and recursively walks `resource.data` URI references so standard/Free Trial projects still get full relationship edges (`contains=1251`, `references=108`, `uses-network=37`, `grants-iam-role=31`, `uses-subnet=30`, `targets-cluster=6`, `targets=2`, `uses-service-account=2`).
- **Hidden Cloud Service Mesh & Network Wiring Exposed**: Live `resource.data` traversal reveals Traffic Director's internal GCP-side mesh objects (`BackendService -> HealthCheck / HttpRoute / TcpRoute`), L4 ingress (`ForwardingRule -> TargetPool -> K8s Service`), NAT IP binding (`Address -> Router`), and KMS rotation lineage (`CryptoKey -> CryptoKeyVersion`).
- **Cross-Layer Blast Radius & Pre-Destroy Auditing**: Links GCP IAM/KMS/Network directly to GKE Autopilot nodes, Dataplane V2 `CiliumEndpoint`s, and ESO Workload Identity while surfacing orphaned resources (`gke-csm-*` firewalls, unattached disks) before `terraform destroy`.

### Pre-Destroy Checklist (`bin/pre_destroy_gcp.sh`)
Run `./bin/pre_destroy_gcp.sh` before `terraform destroy` in `workspaces/gcp` to delete ArgoCD apps, `Service/istio-gateway` (`LoadBalancer`), `openbao` StatefulSet (before PVCs to avoid `pvc-protection` deadlock), and `PVC`s so GCP Forwarding Rules, Target Pools, and Persistent Disks are never orphaned. If `google_compute_network` destroy reports an orphaned Cloud Service Mesh firewall rule (`gke-csm-*`), delete it with `gcloud compute firewall-rules delete <rule> --project <project_id>` and re-run `terraform destroy`.

---

## 8. Opt-In AI Temporal Workload Architecture
AI Temporal orchestration workloads (`factory-orchestrator` and Temporal Helm chart `0.72.0`) run optionally on the same GKE Autopilot foundation. Every Terraform resource and GitOps application defaults to `false` so baseline three-service mesh deployments incur zero Temporal spend. For full hardening rationale, empirical live-cluster findings, FinOps roadmap, and day-2 teardown commands, see [temporal_gcp_architecture_and_runbook.md](./temporal_gcp_architecture_and_runbook.md).

```mermaid
flowchart TB
    subgraph GKE["GKE Autopilot (temporal namespace, PSA baseline/warn restricted)"]
        TWeb["temporal-web (KSA: temporal-web, :8080)"]
        TAdmin["temporal-admintools (KSA: temporal-admintools)"]
        TServer["Temporal Server (frontend/history/matching/worker, :7233 gRPC, :9090 metrics)"]
        Worker["factory-orchestrator-worker (Spot, KSA: temporal-worker, :9091 SDK metrics)"]
        Omes["temporal-omes-smoke Job (Spot, docker.io/temporalio/omes:v0.5.0)"]
        GMP["GMP Collector (PodMonitoring :9090 and :9091)"]
    end

    subgraph GCPServices["Opt-In GCP Services (All default = false)"]
        SQL["Cloud SQL PG16 (PSA /24, ENCRYPTED_ONLY, PD_SSD 20-50GB)"]
        GCS["GCS Artifacts Bucket (UBLA, PAP enforced, 7d delete)"]
        BinAuth["BinAuthz Policy (ALWAYS_DENY, 12-pattern allowlist)"]
        Dash["Cloud Monitoring Dashboard (temporal-stress-overview)"]
    end

    TWeb --> TServer
    TAdmin --> TServer
    Worker --> TServer
    Omes --> TServer
    TServer -->|"TCP 5432 TLS (PSA peering)"| SQL
    Worker -->|"Workload Identity (temp-wrk-wi)"| GCS
    GMP -->|"Scrape /metrics (30s)"| TServer
    GMP -->|"Scrape /metrics (30s)"| Worker
    GMP --> Dash
    BinAuth -.->|"Admits images"| GKE
```

### 8.1 Toggle Matrix (All Default `false`)
| Layer | Toggle | Default | Provisions / Controls |
| :--- | :--- | :--- | :--- |
| Terraform | `enable_temporal_cloudsql` | `false` | `sqladmin` + `servicenetworking` APIs, `/24` PSA range & peering, Cloud SQL PG16 (`db-custom-2-7680`, `ENCRYPTED_ONLY`, `disk_autoresize = true`, `disk_autoresize_limit = 50`, `temporal` + `temporal_visibility` DBs), `temp-srv-wi` (`roles/cloudsql.client`), egress firewall priority `1030` (`TCP 5432`) |
| Terraform | `enable_temporal_artifacts_bucket` | `false` | Regional GCS bucket `<project_id>-temporal-artifacts` (`uniform_bucket_level_access = true`, `public_access_prevention = "enforced"`, 7-day delete lifecycle, `force_destroy` non-prod), `temp-wrk-wi` (`roles/storage.objectUser`) |
| Terraform | `enable_temporal_binauthz_allowlist` | `false` | `google_binary_authorization_policy.temporal_allowlist` (`ALWAYS_DENY`, `ENFORCED_BLOCK_AND_AUDIT_LOG`, 12 patterns) + egress firewall priority `1040` (`TCP 443` via Cloud NAT) |
| Terraform | `enable_temporal_observability` | `false` | `google_monitoring_dashboard.temporal_stress` (Temporal CPU, memory, OOM log metric, GMP `prometheus.googleapis.com/service_requests/counter`) |
| GitOps / Helm | `apps.temporal.enabled` | `false` | Temporal Helm chart `0.72.0` (`syncWave: -10`), per-component `containerSecurityContext` on all 6 components, `standard-rwo` `10Gi` PVC (when Cloud SQL is off), Spot worker selector on GCP |
| GitOps / Helm | `apps.temporal-monitoring.enabled` | `false` | GMP `PodMonitoring` CRDs (`syncWave: -5`) scraping Temporal server (`:9090`, narrowed to `frontend`/`history`/`matching`/`worker`) and `factory-orchestrator-worker` (`:9091`) |
| GitOps / Helm | `apps.temporal-fleet.enabled` | `false` | Namespace PSA labels, 7 Dataplane V2 `NetworkPolicy` manifests, Spot `factory-orchestrator-worker` Deployment, and `temporal-omes-smoke` Job (`syncWave: 0`) |

### 8.2 Key Integration Boundaries
- **Cloud SQL PG16 (PSA/TLS)**: Disables public IPv4 (`ipv4_enabled = false`), enforces `ssl_mode = "ENCRYPTED_ONLY"`, caps disk autoscaling at `50 GB`, and sets `deletion_protection = (var.environment == "prod")`. In-cluster PostgreSQL remains available via `standard-rwo` PVC (`10Gi`) when `enable_temporal_cloudsql = false` to avoid consuming GCP Free Trial `250 GB` `SSD_TOTAL_GB` quota.
- **GCS Artifacts Bucket**: Offloads multi-worker artifacts via `temp-wrk-wi` Workload Identity (`roles/storage.objectUser`), enforcing uniform bucket-level access, public access prevention, and 7-day automatic deletion.
- **GMP `PodMonitoring` (`:9090` / `:9091`)**: Temporal server `0.72.0` exposes unprefixed `service_requests` metrics on `:9090/metrics`; `factory-orchestrator` binds `temporalio.runtime.Runtime` Prometheus telemetry to `TEMPORAL_METRICS_BIND` (`0.0.0.0:9091` in cluster, default empty locally so tests never bind a port).
- **Operational CLI (`skill-temporal`)**: `.agent/skills/skill-temporal/scripts/temporal_fleet.py` provides read-only `status`, `inventory`, `metrics`, `smoke`, `workflow`, `ui` (`8233:8080`), and propose-only `up`/`down` command printers.

---

## 9. Prerequisites, Verification & CI/CD
| Tool | Minimum Version | Role |
| :--- | :--- | :--- |
| `gcloud` | `>= 470.0.0` | ADC login, billing, GKE credentials |
| `terraform` | `>= 1.5.0` | `gcp-bootstrap` & `gcp` provisioning |
| `kubectl` / `helm` | `1.30+` / `3.16+` | Verification & Helm template checks |
| `crossplane` CLI | `>= 1.18` (optional) | Inspecting `XThreeServiceMesh` compositions |
- **Post-Deployment Verifier** (`bin/verify_deployment.py gcp`): Validates platform Deployments, `istio-injection`, `STRICT` mTLS, `AuthorizationPolicy`, all active pods (native `initContainerStatuses` + classic `containerStatuses`), `ClusterSecretStore`, 3 `ExternalSecret`s, ArgoCD `Synced`+`Healthy`, and live E2E HTTP (`/healthz`, signed `POST /api/events`, `GET /api/overview`).
- **Automated CI** (`.github/workflows/apps-ci.yml`): Runs `go vet`, `go test -race`, Python `unittest` (`audit-service` + `test_verify_deployment.py` 9 mock tests), and `kubectl kustomize` validation across `base` and `overlays/{local,aws,gcp}`.
