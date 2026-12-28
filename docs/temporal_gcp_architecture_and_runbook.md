# AI Temporal on GCP: Architecture, Hardening & Operations Runbook

## 1. Executive Summary & Cloud/Free-Tier Trade-Offs

This document is the authoritative technical reference for running AI Temporal orchestration workloads (`factory-orchestrator` + Temporal Helm chart `0.72.0`) on the `managed-cloud-infra` Google Cloud platform (GKE Autopilot, Dataplane V2, Binary Authorization, Cloud SQL PostgreSQL 16, GCS, and GKE Managed Service for Prometheus).

All Temporal infrastructure and GitOps applications are **opt-in and default to `false`**. Baseline deployments of the three-service Istio/CSM mesh carry zero Temporal compute, storage, or database cost until operators explicitly flip toggles for stress tests or multi-worker runs.

### 1.1 Local Dev Server vs. GCP GKE Autopilot
| Dimension | Local Dev Server (Steps 1–6) | GCP GKE Autopilot Stress Stack (Step 7+) |
| :--- | :--- | :--- |
| **Control Plane & Workers** | Single local `temporal server start-dev` process + local Python worker | GKE Autopilot (`REGULAR` channel, first cluster control-plane fee waived) + Spot pods (`cloud.google.com/gke-spot: "true"`) |
| **Persistence** | Embedded SQLite / local ephemeral state | Opt-in Cloud SQL PG16 (`db-custom-2-7680`, Private Services Access, `ENCRYPTED_ONLY`) or in-cluster Postgres (`standard-rwo` `10Gi` PVC) |
| **Artifact Storage** | Local temp dir (`FACTORY_ARTIFACT_DIR`) | Opt-in regional GCS bucket (`<project_id>-temporal-artifacts`, Workload Identity, 7-day auto-delete) |
| **Free Trial Quota Fit** | Zero cloud spend | GCP Free Trial `250 GB` `SSD_TOTAL_GB` cap in `us-central1` limits Autopilot to ~2 nodes (`~100 GB` boot SSD each); `standard-rwo` avoids consuming SSD quota for in-cluster Postgres |
| **Best For** | Workflow determinism unit tests, rapid iteration, activity retries | Multi-worker Spot preemption testing, Cloud SQL TLS/PSA load tests, BinAuthz/Dataplane V2 policy validation, GMP `:9090`/`:9091` telemetry verification |
| **Idle Cost Strategy** | Process stops immediately | Keep all 4 TF toggles and 3 GitOps apps `false`; destroy ephemeral stacks via `temporal_fleet.py down --include-infra` (or pause Cloud SQL with `activation_policy = "NEVER"` once exposed) |

> [!NOTE]
> `projects/factory-orchestrator/src/factory_orchestrator/config.py` defaults `TEMPORAL_METRICS_BIND` to `""` so local dev and pytest runs never bind TCP port `9091` or interfere with parallel tests. In cluster deployments (`worker-deployment.yaml`), `TEMPORAL_METRICS_BIND=0.0.0.0:9091` activates the Rust Core SDK Prometheus exporter.

---

## 2. End-to-End Architecture Diagram

```mermaid
flowchart TB
    Op["Operator Workstation (ADC + kubectl + temporal_fleet.py)"]
    TFE["Terraform (workspaces/gcp-bootstrap + workspaces/gcp)"]

    Op -->|"Keyless Impersonation (time-bound)"| TFE
    Op -->|"Port-forward UI (8233:8080) and Metrics"| TWeb

    subgraph VPC["Custom VPC (10.20.0.0/24, Pods 10.100.0.0/16, Services 10.101.0.0/16)"]
        NAT["Cloud Router + Cloud NAT (ERRORS_ONLY Logs)"]
        FW["VPC Egress Rules (65534 Deny-All, 1000 Internal, 1010 Google APIs, 1020 Metadata, 1030 SQL, 1040 HTTPS)"]

        subgraph GKE["GKE Autopilot (Minimal gke-node SA, VULNERABILITY_BASIC, Dataplane V2)"]
            subgraph NS["Namespace: temporal (PSA enforce: baseline, warn: restricted)"]
                TWeb["temporal-web (KSA: temporal-web, :8080)"]
                TAdmin["temporal-admintools (KSA: temporal-admintools)"]
                TFront["temporal-frontend (:7233 gRPC, :9090 metrics)"]
                TBack["temporal-history / matching / worker (Ringpop 6933-6939, :9090)"]
                Worker["factory-orchestrator-worker (Spot, KSA: temporal-worker, :9091)"]
                Omes["temporal-omes-smoke Job (Spot, omes:v0.5.0)"]
                NP["7 NetworkPolicies (default-deny-all + explicit allows)"]
            end
            GMP["GMP Collector (PodMonitoring :9090 server + :9091 worker)"]
        end
    end

    subgraph Managed["Opt-In GCP Managed Services (All default = false)"]
        SQL["Cloud SQL PG16 (PSA /24, ENCRYPTED_ONLY, PD_SSD 20-50GB)"]
        GCS["GCS Artifacts Bucket (UBLA, PAP enforced, 7d delete)"]
        BinAuth["Binary Authorization (ALWAYS_DENY, 12 patterns)"]
        Mon["Cloud Monitoring Dashboard (temporal-stress-overview)"]
        CAI["Cloud Asset Inventory (cloudasset.googleapis.com)"]
    end

    TFE -->|"Provisions"| VPC
    TFE -->|"Provisions"| Managed
    TWeb -->|"TCP 7233"| TFront
    TAdmin -->|"TCP 7233"| TFront
    TFront -->|"TCP 6933-6939, 7234-7246"| TBack
    Worker -->|"TCP 7233"| TFront
    Omes -->|"TCP 7233"| TFront
    TFront -->|"TCP 5432 TLS (PSA)"| SQL
    TBack -->|"TCP 5432 TLS (PSA)"| SQL
    Worker -->|"Workload Identity (temp-wrk-wi, HTTPS 443)"| GCS
    GMP -->|"Scrape /metrics (30s)"| TFront
    GMP -->|"Scrape /metrics (30s)"| TBack
    GMP -->|"Scrape /metrics (30s)"| Worker
    GMP --> Mon
    FW -.-> NAT
    BinAuth -.->|"Admits images"| GKE
    NP -.->|"Enforced by ADVANCED_DATAPATH"| NS
    Op -.->|"inventory --cai"| CAI
```

---

## 3. Complete Toggle Matrix

### 3.1 Terraform Toggles (`workspaces/gcp` -> `compositions/gcp` -> `modules/gcp/temporal.tf`)
All four variables are `bool` with `default = false` in `modules/gcp/variables.tf`, `workspaces/gcp/variables.tf`, and `workspaces/gcp/envs/dev.tfvars`. Every resource is gated with `count = var.<toggle> ? 1 : 0`.

| Variable | Default | Key Resources Created | Cost / Quota Notes |
| :--- | :--- | :--- | :--- |
| `enable_temporal_cloudsql` | `false` | `sqladmin` + `servicenetworking` APIs; `/24` PSA global internal range & VPC peering; `google_sql_database_instance.temporal` (`POSTGRES_16`, `db-custom-2-7680`, `ZONAL` non-prod / `REGIONAL` prod, `PD_SSD` `20 GB`, `disk_autoresize = true`, `disk_autoresize_limit = 50`, `ipv4_enabled = false`, `ssl_mode = "ENCRYPTED_ONLY"`, `deletion_protection = (env == "prod")`); `temporal` + `temporal_visibility` DBs; `wi_temporal_server` (`temp-srv-wi`, `roles/cloudsql.client`); firewall `allow_temporal_cloudsql_egress` (priority `1030`, `TCP 5432` to PSA `/24`) | Primary recurring billable driver when enabled (`db-custom-2-7680` runs 24/7 unless stopped or destroyed). Leave `false` to use cheaper in-cluster Postgres on `standard-rwo`. |
| `enable_temporal_artifacts_bucket` | `false` | `google_storage_bucket.temporal_artifacts` (`<project_id>-temporal-artifacts`, `<= 49` chars, regional, `uniform_bucket_level_access = true`, `public_access_prevention = "enforced"`, 7-day `Delete` lifecycle, `force_destroy` non-prod); `wi_temporal_worker` (`temp-wrk-wi`, `roles/storage.objectUser` scoped to bucket) | Minimal idle cost (pennies/GB); auto-deletes objects after 7 days. |
| `enable_temporal_binauthz_allowlist` | `false` | firewall `allow_https_egress` (priority `1040`, `0.0.0.0/0` `TCP 443` via Cloud NAT) | Zero direct resource cost; required to pull `docker.io/temporalio/*` through the priority `65534` deny-all egress. With image enforcement on, also set `allow_temporal_images` in `workspaces/gcp-bootstrap`. |
| `enable_temporal_observability` | `false` | `google_monitoring_dashboard.temporal_stress` (`temporal-stress-overview` with 4 widgets: pod CPU, pod memory, `k8s_oom_events` log metric, and `prometheus.googleapis.com/service_requests/counter`) | Dashboard itself is free; GMP metric ingestion bills by sample volume beyond free tier. |

Key conditional outputs in `modules/gcp/outputs.tf` (return `null` when toggled off):
- `temporal_cloudsql_connection_name`
- `temporal_cloudsql_private_ip`
- `temporal_artifacts_bucket_name`
- `temporal_server_wi_email`
- `temporal_worker_wi_email`

### 3.2 GitOps / Helm Application Toggles (`gitops-platform/values*.yaml`)
All three apps default to `enabled: false` in `values.yaml`, `values-gcp.yaml`, and `values-gcp-staging.yaml`.

| App Key | Default | Sync Wave | Source / Chart | Key Configuration & Cost / Quota Notes |
| :--- | :--- | :--- | :--- | :--- |
| `apps.temporal` | `false` | `-10` | `https://go.temporal.io/helm-charts` (`temporal` `0.72.0`) | `replicaCount: 1`, `server.metrics.prometheus.timerType: histogram`, `cassandra`/`elasticsearch`/`prometheus`/`grafana` disabled, `web`/`admintools` enabled. Per-component `containerSecurityContext` on all 6 components. In-cluster Postgres uses `standard-rwo` `10Gi` PVC (avoids `SSD_TOTAL_GB` quota; disable when `enable_temporal_cloudsql = true`). GCP overrides pin `server.worker` to Spot (`cloud.google.com/gke-spot: "true"`). |
| `apps.temporal-monitoring` | `false` | `-5` | `gitops-platform/fleet/apps/addons/temporal-monitoring` | Two `monitoring.googleapis.com/v1` `PodMonitoring` CRDs scraping `/metrics` every `30s`: `temporal-server` (`:9090`, narrowed to `frontend`/`history`/`matching`/`worker`) and `factory-orchestrator-worker` (`:9091`). |
| `apps.temporal-fleet` | `false` | `0` | `gitops-platform/fleet/apps/temporal-fleet` | `Namespace/temporal` (PSA labels), 7 `NetworkPolicy` manifests, Spot `factory-orchestrator-worker` Deployment (`TEMPORAL_METRICS_BIND=0.0.0.0:9091`, `readOnlyRootFilesystem: true`, non-root `10001`), and Spot `temporal-omes-smoke` Job (`docker.io/temporalio/omes:v0.5.0`, `ttlSecondsAfterFinished: 600`). Keep `false` when idle. |

> [!WARNING]
> Before enabling `apps.temporal-fleet.enabled: true`, pass the output of `bin/render_platform_values.sh gcp` to Helm, which sets the worker image, and set the empty `FACTORY_ARTIFACT_BUCKET` env var in `gitops-platform/fleet/apps/temporal-fleet/worker-deployment.yaml` via Kustomize patch/overlay.

---

## 4. Security & Hardening Posture + Empirical Lessons Learned

### 4.1 Hardening Controls Implemented
- **GKE Autopilot Node SA Limitation (`modules/gcp/main.tf`)**: Dedicated `google_service_account.gke_nodes` (`<project<=12>-<env<=6>-gke-node`) with 5 minimal roles (`roles/logging.logWriter`, `roles/monitoring.metricWriter`, `roles/monitoring.viewer`, `roles/stackdriver.resourceMetadata.writer`, `roles/artifactregistry.reader`) is provisioned, but `node_config.service_account` is omitted from `google_container_cluster.autopilot_cluster` because Autopilot ignores it and causes perpetual ForceNew cluster replacement (see Lesson 4 below).
- **GKE Security Posture Scanning (`modules/gcp/main.tf`)**: Enabled `security_posture_config { mode = "BASIC"; vulnerability_mode = "VULNERABILITY_BASIC" }`.
- **Bootstrap IAM Guardrails (`workspaces/gcp-bootstrap/main.tf`)**: `terraform-deployer` holds `roles/resourcemanager.projectIamAdmin` gated by CEL condition `delegated-workload-roles-only` (`hasOnly` allowlist of 10 approved roles, including the 4 newly allowlisted node SA logging/monitoring roles). Developer SA impersonation expires automatically via `request.time < timestamp(var.impersonation_expiry_rfc3339)` (default `2027-01-01T00:00:00Z`), with optional `ci_wif_impersonation` for keyless CI.
- **Binary Authorization (`ALWAYS_DENY`)**: with `enable_binauthz_enforcement` in `workspaces/gcp-bootstrap`, `google_binary_authorization_policy.image_allowlist` enforces `ENFORCED_BLOCK_AND_AUDIT_LOG` with `default_admission_rule.evaluation_mode = "ALWAYS_DENY"`. `allow_temporal_images` adds the Temporal patterns below:
  1. `gke.gcr.io/*`
  2. `gcr.io/gke-release/*`
  3. `us-docker.pkg.dev/gke-release/*`
  4. `${var.region}-artifactregistry.gcr.io/gke-release/*`
  5. `${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.apps.repository_id}/*`
  6. `docker.io/temporalio/*`
  7. `docker.io/bitnami/*`
  8. `docker.io/library/postgres`
  9. `docker.io/library/postgres:*`
  10. `docker.io/aquasec/*`
  11. `ghcr.io/aquasecurity/*`
  12. `registry.k8s.io/*`
- **Cloud SQL PG16 Hardening (`modules/gcp/temporal.tf`)**: `ipv4_enabled = false`, Private Services Access peering over internal `/24`, `ssl_mode = "ENCRYPTED_ONLY"`, `disk_autoresize = true`, `disk_autoresize_limit = 50`, and `deletion_protection = (var.environment == "prod")`.
- **Cloud NAT Logging (`modules/gcp/vpc.tf`)**: Switched `log_config.filter` from `ALL` to `ERRORS_ONLY` to eliminate noisy success-flow logs while retaining translation failure visibility.
- **Namespace PSA & Dataplane V2 `NetworkPolicy` (`temporal-fleet/`)**: `Namespace/temporal` enforces `pod-security.kubernetes.io/enforce: baseline` and `pod-security.kubernetes.io/warn: restricted`. Seven policies enforce default-deny ingress/egress with explicit allows:
  - `default-deny-all` (Ingress + Egress)
  - `allow-dns-egress` (`kube-system` + `169.254.20.10/32` UDP/TCP `53`)
  - `allow-temporal-internal` (intra-namespace TCP `6933`, `6934`, `6935`, `6939`, `7233`, `7234`, `7235`, `7236`, `7239`, `7243`, `7246`)
  - `allow-temporal-metrics-ingress` (TCP `9090`, `9091`)
  - `allow-temporal-cloudsql-egress` (`10.0.0.0/8` TCP `5432` — narrow to exact PSA `/24` per environment)
  - `allow-https-egress` (TCP `443`)
  - `allow-gke-metadata-egress` (`169.254.169.254/32` TCP `80`, `443`, `988`)
- **Secret Hygiene**: Stripped `kubectl.kubernetes.io/last-applied-configuration` annotation from live `temporal/temporal-sql-secret` so plaintext base64 payloads do not linger in annotations.

### 4.2 Empirical Live-Cluster Lessons Learned
Every item below was caught empirically during live pre-checks and applies against `<GCP_PROJECT_ID>` (`us-central1`):

1. **BinAuthz Live System Registry (`us-central1-artifactregistry.gcr.io/gke-release/*`), Wildcard Rules & Short Docker Hub Refs**:
   Pre-apply inspection of all running pods and initContainers showed `kube-system`, `gke-gmp-system`, and `gke-managed-*` pulling from `us-central1-artifactregistry.gcr.io/gke-release/gke-release/...`. Without `${var.region}-artifactregistry.gcr.io/gke-release/*`, enabling `ALWAYS_DENY` blocks GKE system pods. BinAuthz rejects mid-path/trailing image-name wildcards like `docker.io/library/postgres*`; use exact `docker.io/library/postgres` plus tag wildcard `docker.io/library/postgres:*`. Additionally, BinAuthz `ALWAYS_DENY` rejects short Docker Hub refs emitted by the chart (e.g., `temporalio/server:1.29.1`, `temporalio/ui:2.42.1`, `temporalio/admin-tools:...`), so `gitops-platform/values.yaml` explicitly pins fully qualified `docker.io/temporalio/{server,ui,admin-tools}` repositories (and `omes-stress-job.yaml` pins `docker.io/temporalio/omes:v0.5.0`).
2. **Dataplane V2 (`ADVANCED_DATAPATH`) Enforces `NetworkPolicy` Natively**:
   Even when `cluster.addonsConfig.networkPolicyConfig.disabled` shows `true` (legacy Calico addon field), Dataplane V2 (Cilium) actively enforces Kubernetes `NetworkPolicy`. Initial default-deny policies would have broken:
   - Temporal Ringpop cluster membership without TCP `6933`, `6934`, `6935`, `6939` (and internal/mTLS `7236`, `7243`, `7246`).
   - GKE NodeLocal DNSCache without `169.254.20.10/32` UDP/TCP `53`.
   - GKE Autopilot Workload Identity token fetches without metadata server `169.254.169.254/32` TCP `80`, `443`, `988`.
3. **Helm Chart `temporal-0.72.0` Schema Traps**:
   Inspecting live schema (`helm show values temporalio/temporal --version 0.72.0`) proved two silent no-ops:
   - `server.securityContext` sets `PodSecurityContext`, not container security context. Container hardening (`runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `capabilities.drop: ["ALL"]`) must be set per component via `containerSecurityContext` on all 6 keys: `server.frontend`, `server.history`, `server.matching`, `server.worker`, `web`, and `admintools`.
   - Only one top-level `serviceAccount` key exists; `web.serviceAccount` and `admintools.serviceAccount` are ignored. Isolate `temporal-web` and `temporal-admintools` onto dedicated KSAs (`automountServiceAccountToken: false`) post-render/post-install so they never inherit the `temporal-server` Workload Identity SA (`temp-srv-wi`).
4. **GKE Autopilot Node SA Immutability & Ignored `node_config.service_account`**:
   Autopilot rejects `UpdateCluster` requests setting `cluster_autoscaling.auto_provisioning_defaults.service_account` with HTTP 400 (`Overriding Autopilot autoscaling settings is not allowed`). Live cluster replacement also proved Autopilot ignores `node_config.service_account` (`nodeConfig.serviceAccount`, `autoprovisioningNodePoolDefaults.serviceAccount`, and NAP node pools remain `default`), causing perpetual ForceNew replacement drift in Terraform. `modules/gcp/main.tf` therefore omits `node_config.service_account` while retaining `security_posture_config` (`mode = "BASIC"`, `vulnerability_mode = "VULNERABILITY_BASIC"`).
5. **Temporal `0.72.0` Web UI & Metrics Defaults**:
   - `svc/temporal-web` listens on port `8080/TCP` (not `8233`); `temporal_fleet.py ui` forwards local `8233:8080`.
   - Temporal server emits unprefixed `service_requests` on `:9090/metrics` (`service_requests=True, temporal_service_requests=False` confirmed live with `968` samples) unless `server.metrics.prefix` is configured.
6. **VPC Firewall Tag Constraint on Autopilot**:
   Autopilot manages node network tags and service accounts, so `target_tags` / `target_service_accounts` cannot be pinned on `allow_temporal_cloudsql_egress` or `allow_https_egress` without `node_pool_auto_config` wiring. Enforce workload-level egress scoping via Kubernetes `NetworkPolicy`.

---

## 5. Observability, Telemetry & FinOps

### 5.1 Metrics Architecture (`:9090` Server & `:9091` Worker SDK)
- **Temporal Server (`:9090/metrics`)**: Configured with `server.metrics.prometheus.timerType: histogram`. Scraped every `30s` by `PodMonitoring/temporal-server`, narrowed via `matchExpressions` to `frontend`, `history`, `matching`, and `worker` (excludes `web`, `admintools`, `schema-1`). Emits unprefixed `service_requests` by default (`prometheus.googleapis.com/service_requests/counter` in GMP).
- **`factory-orchestrator` Worker (`:9091/metrics`)**: `config.py` defines frozen `WorkerConfig` and `load_config()` reading `TEMPORAL_METRICS_BIND` (default `""`). `worker.py` defines `build_runtime(metrics_bind: str)` constructing `Runtime(telemetry=TelemetryConfig(metrics=PrometheusConfig(bind_address=bind)))` and passing `runtime=runtime` to `Client.connect(...)`. `workflows.py` stays strictly free of `os`/`config` imports to preserve Temporal replay determinism. Scraped every `30s` by `PodMonitoring/factory-orchestrator-worker`.
- **Cloud Logging & Log Metrics (`modules/gcp/telemetry.tf`)**:
  - `drop_health_probes` exclusion drops `200 OK` `/healthz` and `/readyz` logs (excluding `openbao`, `kube-system`, `external-secrets`, `trivy-system`) to preserve the `50 GiB/mo` free tier.
  - Log-based metrics: `istio_5xx_errors`, `eso_sync_failures`, `k8s_oom_events`.

### 5.2 `skill-temporal` CLI Reference (`.agent/skills/skill-temporal/scripts/temporal_fleet.py`)
Stdlib Python 3 wrapper (`shell=False`, zero implicit apply/destroy):

| Subcommand | Mode | Purpose |
| :--- | :--- | :--- |
| `status` | Read-only | Checks `kubectl` context, `temporal` pods, `PodMonitoring` CRDs, and `temporal operator cluster health` |
| `inventory` | Read-only | Single-pane table: context, pods (with Spot check `cloud.google.com/gke-spot`), PVC GiB vs `250 GiB` Free Trial `SSD_TOTAL_GB` quota (`80%` warning), `PodMonitoring`; optional `--project <id>` adds Cloud SQL, GCS, BinAuthz; optional `--cai` adds `gcloud asset search-all-resources` billable resource summary |
| `metrics` | Read-only | Checks `PodMonitoring` and scrapes `:9090/metrics` + `:9091/metrics` via ephemeral `kubectl port-forward` + stdlib HTTP GET (works on `readOnlyRootFilesystem: true` pods with no `curl`/`wget`); pass `--require-worker` when worker fleet should be up |
| `smoke` | Synthetic | Runs `cluster health` -> `workflow start` -> `describe` -> `list` -> `terminate` cleanup |
| `workflow` | Read / Ops | Wraps `list`, `describe`, `query`, `update`, `cancel`, and `history` (via `admintools` pod or local `temporal` binary) |
| `ui` | Read-only | Forwards `svc/temporal-web:8080` to local `http://127.0.0.1:8233` (override with `--local-port` / `--remote-port`) |
| `up` | Print-only | Prints reviewable Terraform plan + Helm template + `kubectl apply -k` commands (`--cloudsql on|off`, `--artifacts-bucket on|off`, `--fleet on|off`) |
| `down` | Print-only | Prints reviewable `kubectl delete -k`, `helm uninstall`, and (`--include-infra`) `terraform plan -destroy` commands with `-var="enable_gcp=true"` and `-var="deletion_protection=false"` |

### 5.3 Codified Reliability, Failure & Cost MVP Roadmap
Phase 1 item 1 (`:9091` worker SDK metrics) and item 4 (`temporal_fleet.py inventory`) are **implemented**. Remaining roadmap items stay toggle-gated (`default = false`):

- **Completed (MVP)**:
  - `factory-orchestrator` `:9091` Prometheus exporter (`config.py`, `worker.py`, `tests/test_metrics.py`, `23` pytest tests passing).
  - `temporal_fleet.py inventory` single-pane live inventory + optional `--project` / `--cai`.
- **Remaining MVP**:
  1. **Notification channels + orphan alerts + labels** (`modules/gcp/{variables.tf,telemetry.tf,temporal.tf,main.tf}`): add `enable_telemetry_notifications` (`default = false`) + `alert_notification_email`; attach channels to `istio_5xx_alert`; add alerts for `eso_sync_failures`, `k8s_oom_events`, `BackOff`/restarts, BinAuthz denials, `deny_all_egress` denies, NAT drops; add `labels`/`user_labels`/`resource_labels` (`workload`, `ephemeral`, `env`, `managed_by`) and `temporal_cloudsql_activation_policy` (`"ALWAYS"` / `"NEVER"`).
  2. **Budget `all_updates_rule`** (`workspaces/gcp-bootstrap/{variables.tf,main.tf}`): add `budget_pubsub_topic`, `budget_notification_channels`, and `FORECASTED_SPEND` threshold rules (`0.80` / `1.00`). Alert-only — never auto-destroy.
- **Phase 2 (SLOs, Dashboard Depth & FinOps Export)**:
  1. **Temporal SLOs & dashboard widgets** (`modules/gcp/temporal_slos.tf`, gated by `enable_temporal_slos = false`): frontend RPC availability (`99.5%` dev / `99.9%` prod), workflow success rate, `factory-orchestrator` schedule-to-start latency p95, task queue backlog, worker slot saturation, `service_error_with_type`, restart count, and Cloud SQL CPU/backends/disk.
  2. **Optional BigQuery billing dataset + `temporal_fleet.py cost`** (`modules/gcp/finops.tf`, gated by `enable_billing_export_dataset = false`): graceful CLI snapshot without BQ, optional billing export query when admin sink enabled.
  3. **AWS parity**: mirror SLO/alert tags in `modules/aws/telemetry.tf`.

---

## 6. Day-2 Operator & Teardown Runbook

All mutating commands below are explicit plan-then-apply steps. Review every saved plan before running `terraform apply`; never use approval-skipping flags.

### 6.1 Bootstrap (One-Time per Project)
```bash
cd <REPO_ROOT>/projects/managed-cloud-infra

# Authenticate personal ADC and set quota project for Billing Budgets API
gcloud auth application-default login
export USER_PROJECT_OVERRIDE=true

# Plan and review bootstrap (creates project, tfstate bucket, $50/mo budget, terraform-deployer SA)
terraform -chdir=workspaces/gcp-bootstrap init
terraform -chdir=workspaces/gcp-bootstrap plan -input=false -out=tfbootstrap.plan

# After reviewing tfbootstrap.plan:
terraform -chdir=workspaces/gcp-bootstrap apply tfbootstrap.plan
```
Re-apply `workspaces/gcp-bootstrap` whenever `deployer_project_iam_admin` `hasOnly` roles change (e.g., before applying `google_service_account.gke_nodes`).

### 6.2 Provision or Update Ephemeral Temporal Stack
```bash
cd <REPO_ROOT>/projects/managed-cloud-infra

# Print toggle commands via skill-temporal (propose-only; inspect before running)
python3 .agent/skills/skill-temporal/scripts/temporal_fleet.py up --cloudsql on --artifacts-bucket on --fleet off

# Plan GCP infra with opt-in Temporal toggles (ephemeral dev uses deletion_protection=false)
terraform -chdir=workspaces/gcp init
terraform -chdir=workspaces/gcp plan -input=false \
  -var-file=envs/dev.tfvars \
  -var="enable_gcp=true" \
  -var="deletion_protection=false" \
  -var="enable_temporal_cloudsql=true" \
  -var="enable_temporal_artifacts_bucket=true" \
  -var="enable_temporal_binauthz_allowlist=true" \
  -var="enable_temporal_observability=true" \
  -out=tfplan

# After explicit review and approval of tfplan:
terraform -chdir=workspaces/gcp apply tfplan

# Fetch isolated kubeconfig (never overwrite /etc/rancher/k3s/k3s.yaml)
export KUBECONFIG=~/.kube/gke-dev.yaml
gcloud container clusters get-credentials three-service-mesh-dev-gke \
  --region us-central1 \
  --project <gcp-project-id>
```

### 6.3 Render & Apply GitOps / Kubernetes Manifests
```bash
cd <REPO_ROOT>/projects/managed-cloud-infra

# Validate Helm deep-merge before applying
helm template test-release gitops-platform/ \
  -f gitops-platform/values.yaml \
  -f gitops-platform/values-gcp-staging.yaml \
  --set apps.temporal.enabled=true \
  --set apps.temporal-monitoring.enabled=true >/dev/null

# Apply Temporal namespace (PSA), Dataplane V2 NetworkPolicies, and GMP PodMonitoring
kubectl apply -f gitops-platform/fleet/apps/temporal-fleet/namespace.yaml
kubectl apply -f gitops-platform/fleet/apps/temporal-fleet/network-policy.yaml
kubectl apply -k gitops-platform/fleet/apps/addons/temporal-monitoring/

# After installing Temporal Helm chart 0.72.0 with Cloud SQL TLS + per-component containerSecurityContext:
# Create/patch dedicated temporal-web and temporal-admintools KSAs (automountServiceAccountToken: false)
# Only apply worker-deployment.yaml / omes-stress-job.yaml after setting the worker image (localhost:5000/... is the local one) and FACTORY_ARTIFACT_BUCKET
```

### 6.4 Day-2 Verification & Operations
```bash
cd <REPO_ROOT>
export KUBECONFIG=~/.kube/gke-dev.yaml

# Single-pane inventory (pods, Spot check, PVCs vs 250 GiB quota, Cloud SQL, GCS, BinAuthz, CAI)
python3 .agent/skills/skill-temporal/scripts/temporal_fleet.py inventory --project <gcp-project-id> --cai | bin/rtk

# Health check + Prometheus scrape (:9090 server; add --require-worker when fleet is on)
python3 .agent/skills/skill-temporal/scripts/temporal_fleet.py status | bin/rtk
python3 .agent/skills/skill-temporal/scripts/temporal_fleet.py metrics | bin/rtk

# Non-destructive smoke workflow (health -> start -> describe -> list -> terminate)
python3 .agent/skills/skill-temporal/scripts/temporal_fleet.py smoke --workflow-id smoke-check | bin/rtk

# Inspect workflows or forward Web UI (http://127.0.0.1:8233 -> svc/temporal-web:8080)
python3 .agent/skills/skill-temporal/scripts/temporal_fleet.py workflow list --limit 20 | bin/rtk
python3 .agent/skills/skill-temporal/scripts/temporal_fleet.py ui --local-port 8233
```

### 6.5 Clean Teardown Runbook
Verify `kubectl config current-context` and confirm a non-production project before running any teardown step.

```bash
cd <REPO_ROOT>

# 1. Print full teardown sequence (propose-only)
python3 .agent/skills/skill-temporal/scripts/temporal_fleet.py down --include-infra

# 2. Remove ephemeral worker fleet, NetworkPolicies, and GMP PodMonitoring
kubectl delete -k projects/managed-cloud-infra/gitops-platform/fleet/apps/temporal-fleet/ --ignore-not-found
kubectl delete -k projects/managed-cloud-infra/gitops-platform/fleet/apps/addons/temporal-monitoring/ --ignore-not-found

# 3. Uninstall Temporal Helm release (if installed imperatively)
helm uninstall temporal --namespace temporal

# 4. Run mesh pre-destroy hook to clear LoadBalancers, OpenBao StatefulSet, and PVCs before TF destroy
cd projects/managed-cloud-infra
./bin/pre_destroy_gcp.sh

# 5. Plan full GCP teardown matching every active toggle used during apply
terraform -chdir=workspaces/gcp plan -destroy \
  -var-file=envs/dev.tfvars \
  -var="enable_gcp=true" \
  -var="deletion_protection=false" \
  -var="enable_temporal_cloudsql=true" \
  -var="enable_temporal_artifacts_bucket=true" \
  -var="enable_temporal_binauthz_allowlist=true" \
  -var="enable_temporal_observability=true" \
  -out=tfdestroy.plan

# 6. Review tfdestroy.plan carefully; only after explicit approval:
terraform -chdir=workspaces/gcp apply tfdestroy.plan
```
If `google_compute_network` destroy fails due to an orphaned Cloud Service Mesh firewall rule (`gke-csm-*`), remove it with `gcloud compute firewall-rules delete <rule> --project <gcp-project-id>` and re-run the destroy plan and apply.
