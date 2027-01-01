# Getting Started: Dev Kubernetes Platform on Google Cloud

## 1. Overview & Architecture Summary
This guide deploys a secure, cost-optimized development Kubernetes platform on Google Cloud using a two-tier Terraform workflow (`workspaces/gcp-bootstrap` + `workspaces/gcp`) and GitOps (`ArgoCD` + `Kustomize` + `Crossplane v2`). The platform runs a three-service Istio mesh (`edge-gateway` Go, `cloud-boot-app` Java, `audit-service` Python) with `STRICT` mTLS and External Secrets Operator (ESO) pulling credentials from GCP Secret Manager via Workload Identity.

```mermaid
flowchart LR
    Dev["Developer ADC"] -->|Keyless Impersonation| SA["terraform-deployer SA"]
    SA --> State["GCS Remote State Bucket"]
    SA --> VPC["VPC + Cloud Router / NAT"]
    subgraph GKE["GKE Autopilot (Private Nodes, Workload Identity)"]
        Istio["Istio CNI + istiod + Gateway"]
        ESO["External Secrets Operator"]
        Apps["edge-gateway -> cloud-boot-app + audit-service"]
    end
    VPC --> GKE
    ESO -->|Workload Identity| SM["GCP Secret Manager"]
    Istio -->|JSON Access Logs| Log["Cloud Logging (Probe Exclusion + Metrics)"]
```

## 2. Objectives (What You Will Build)
- Create an isolated GCP development project linked to a `$50/mo` budget alert (`25%`, `50%`, `100%`).
- Establish a keyless Terraform workflow using Service Account Impersonation (zero JSON key files).
- Provision a private GKE Autopilot cluster with Cloud KMS encryption, Artifact Registry, Cloud NAT, and cost-controlled Cloud Logging/Monitoring.
- Deploy and verify end-to-end 3-service Istio `STRICT` mTLS traffic and Secret Manager secret synchronization.

## 3. Cost & Free Trial Safeguards
> [!NOTE]
> GKE Autopilot waives the cluster management fee (`~$74.40/month` savings) for one cluster per billing account. You pay only for pod CPU, memory, and ephemeral storage requests.

> [!WARNING]
> **Idle Network & LoadBalancer Costs**: Cloud NAT incurs `~$0.045/hour` (`~$32.85/month`) plus data processing, and an Istio `LoadBalancer` forwarding rule incurs `~$18/month` even when idle. Always run `terraform destroy` in `workspaces/gcp` between dev sessions to preserve your `$300` Free Trial credits.

- **Budget Alerts**: `workspaces/gcp-bootstrap` sets alerts at `25%`, `50%`, and `100%` of `monthly_budget_usd` (default `$50`).
- **Log Ingestion Filter**: `modules/gcp/telemetry.tf` drops `/healthz`, `/readyz`, and `kube-probe` logs before ingestion to stay within the `50 GiB/month` free tier.

## 4. Before You Begin (Prerequisites)

| Tool / Permission | Requirement | Purpose |
| :--- | :--- | :--- |
| `gcloud` CLI | `>= 470.0.0` | Auth, billing lookup, GKE kubeconfig |
| `terraform` | `>= 1.5.0` | Bootstrap & platform provisioning |
| `kubectl` | `1.30+` | Cluster verification & smoke tests |
| `podman` or `docker` | Latest | Build & push container images to Artifact Registry |
| `python3` | `>= 3.10` | Run `bin/verify_deployment.py` |
| GCP IAM Roles | `roles/billing.admin`, `roles/resourcemanager.projectCreator` | Create project & link Free Trial billing |

Authenticate with Application Default Credentials (ADC) and consent to the `cloud-platform` scope:
```bash
gcloud auth login
gcloud auth application-default login
gcloud billing accounts list
```

## 5. Step 1: Bootstrap Identity & Remote State (One-Time Setup)
> [!IMPORTANT]
> Run `workspaces/gcp-bootstrap` once using your personal GCP identity. Keep this workspace permanent; it creates the project, versioned GCS state bucket, budget alerts, and `terraform-deployer` Service Account.

**Codified Script (Recommended — handles ADC quota-project billing override automatically):**
```bash
cd projects/managed-cloud-infra
./.agent/skills/skill-gcp-troubleshooting/scripts/bootstrap_gcp_project.sh <BILLING_ACCOUNT_ID> <DEVELOPER_USER_EMAIL>
```

<details>
<summary>Manual Equivalent (Step 1)</summary>

```bash
terraform -chdir=workspaces/gcp-bootstrap init
terraform -chdir=workspaces/gcp-bootstrap plan -var-file=../../config/project.tfvars \
  -var="billing_account_id=<BILLING_ACCOUNT_ID>" \
  -var="developer_user_email=<DEVELOPER_USER_EMAIL>" \
  -out=tfplan
terraform -chdir=workspaces/gcp-bootstrap apply tfplan
```
</details>

> [!NOTE]
> If `google_billing_budget.dev` fails with `403 SERVICE_DISABLED` (`billingbudgets.googleapis.com` requires a quota project on ADC), set your new project as the billing/quota override and re-apply:
> `USER_PROJECT_OVERRIDE=true GOOGLE_BILLING_PROJECT=$(terraform -chdir=workspaces/gcp-bootstrap output -raw project_id) terraform -chdir=workspaces/gcp-bootstrap apply tfplan`

Capture the outputs for Step 2:
```bash
export GCP_PROJECT_ID=$(terraform -chdir=workspaces/gcp-bootstrap output -raw project_id)
export STATE_BUCKET=$(terraform -chdir=workspaces/gcp-bootstrap output -raw state_bucket_name)
export DEPLOYER_SA=$(terraform -chdir=workspaces/gcp-bootstrap output -raw deployer_service_account_email)
```

## 6. Step 2: Deploy Platform Infrastructure (`workspaces/gcp`)
**Codified Scripts (Recommended — `dev` or HA `staging`):**
```bash
# 2a. Provision VPC, GKE Autopilot, Cloud Service Mesh, KMS, Artifact Registry & push the service images
./.agent/skills/skill-gcp-troubleshooting/scripts/deploy_gcp_infra.sh staging   # or: dev

# 2b. Isolate kubeconfig, seed Secret Manager, install ArgoCD, wait for asm-managed, bind ESO WI & apply the application
./.agent/skills/skill-gcp-troubleshooting/scripts/bootstrap_gcp_mesh.sh staging  # or: dev
```

<details>
<summary>Manual Equivalent (Step 2)</summary>

Initialize `workspaces/gcp` using the GCS remote state bucket and keyless SA impersonation:
```bash
terraform -chdir=workspaces/gcp init \
  -backend-config="bucket=${STATE_BUCKET}" \
  -backend-config="prefix=platform/dev" \
  -backend-config="impersonate_service_account=${DEPLOYER_SA}"
```

Capture your workstation public IP for GKE Master Authorized Networks, then plan and apply:
```bash
export MY_IP="$(curl -s https://ifconfig.me)/32"
terraform -chdir=workspaces/gcp plan \
  -var-file=../../config/project.tfvars -var-file=envs/dev.tfvars \
  -var="gcp_project_id=${GCP_PROJECT_ID}" \
  -var="impersonate_service_account=${DEPLOYER_SA}" \
  -var="master_authorized_cidrs=[{cidr_block=\"${MY_IP}\",display_name=\"workstation\"}]" \
  -out=tfplan
terraform -chdir=workspaces/gcp apply tfplan
```

Names are set in `config/project.tfvars` and `workspaces/gcp/envs/<env>.tfvars` and nowhere else. Read them back, push the images, seed Secret Manager, and bootstrap ArgoCD + `gitops-platform` (see [configuration](configuration.md)):
```bash
names=$(python3 bin/deployment.py gcp) && eval "${names}"     # CLUSTER_NAME, REGION, REGISTRY, SERVICES and the rest
gcloud auth print-access-token | podman login -u oauth2accesstoken --password-stdin "${REGISTRY%%/*}"

# Ensure .dockerignore excludes **/.terraform in ../cloud-boot-app to avoid build-context OOM
for svc in $(python3 bin/deployment.py gcp services); do
  context="apps/${svc}"; [ -d "${context}" ] || context="../${svc}"
  podman build -t "${REGISTRY}/${svc}:${IMAGE_TAG}" "${context}" && podman push "${REGISTRY}/${svc}:${IMAGE_TAG}"
done

# Seed GCP Secret Manager values before ESO syncs Wave -1 (rules: config/secrets.json)
python3 bin/generate_secrets.py gcp --only edge-gateway --only cloud-boot-app --only audit-service
# Create the database login with the stored password; run it again after rotating cloud-boot-app
python3 bin/set_database_password.py gcp
# Self-signed gateway certificate, valid for 30 days: run this again to renew it
./bin/seed_gateway_cert.sh gcp

# Install gke-gcloud-auth-plugin and isolate KUBECONFIG from on-prem /etc/rancher/k3s/k3s.yaml
gcloud components install gke-gcloud-auth-plugin --quiet
export KUBECONFIG="${HOME}/.kube/gke-dev.yaml"
gcloud container clusters get-credentials "${CLUSTER_NAME}" \
  --region "${REGION}" --project "${PROJECT_ID}"

# Install ArgoCD + root gitops-platform Applications (Cloud Service Mesh values-gcp.yaml disables self-hosted Istio control plane)
helm repo add argo https://argoproj.github.io/argo-helm && helm repo update
helm upgrade --install argocd argo/argo-cd -n argocd --create-namespace --set server.service.type=ClusterIP --wait
./bin/render_platform_values.sh gcp > "${HOME}/.kube/mci-gcp-${ENVIRONMENT}-values.yaml"
values=(-f gitops-platform/values.yaml)
for file in $(python3 bin/deployment.py gcp platform_values_files); do values+=(-f "gitops-platform/${file}"); done
helm template gitops-platform ./gitops-platform "${values[@]}" \
  -f "${HOME}/.kube/mci-gcp-${ENVIRONMENT}-values.yaml" | kubectl apply -f -

# Wait for Cloud Service Mesh (asm-managed) & external-secrets-webhook, bind ESO Workload Identity, then apply the application
gcloud container fleet mesh describe --project "${GCP_PROJECT_ID}"  # wait until controlPlaneManagement & dataPlaneManagement = ACTIVE
kubectl rollout status deployment/external-secrets-webhook -n external-secrets --timeout=180s
kubectl annotate sa external-secrets -n external-secrets \
  iam.gke.io/gcp-service-account="${EXTERNAL_SECRETS_EMAIL}" --overwrite
kubectl rollout restart deployment/external-secrets -n external-secrets
bin/render_overlay.py gcp | kubectl apply -f -
```
</details>

## 7. Step 3: Verification & Smoke Tests
Verify Cloud Service Mesh (`asm-managed`), ESO secret sync, pod readiness (`2/2`), and live E2E traffic:
```bash
# 1. Cluster & Cloud Service Mesh health probe (Fleet mesh, nodes, webhooks, ArgoCD, ESO, 2/2 pods)
python3 .agent/skills/skill-gcp-troubleshooting/scripts/check_gke_cluster_health.py \
  --project "${GCP_PROJECT_ID}" --kubeconfig "${KUBECONFIG}"

# 2. Full platform + STRICT mTLS + live E2E HTTPS suite (/healthz, signed POST /api/events, /api/overview)
python3 bin/verify_deployment.py gcp

# 3. Direct LoadBalancer smoke test
export GW_IP=$(kubectl get svc istio-gateway -n istio-system -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
kubectl get secret gateway-tls -n istio-system -o jsonpath='{.data.tls\.crt}' | base64 -d > gateway.crt
# The certificate names no address, so tell curl which name to check: port 80 only redirects to HTTPS
GW_NAME=$(openssl x509 -in gateway.crt -noout -subject -nameopt multiline | sed -n 's/ *commonName *= //p')
curl -fsS --cacert gateway.crt --resolve "${GW_NAME}:443:${GW_IP}" "https://${GW_NAME}/healthz"
```
Expected `verify_deployment.py gcp` coverage (`22/22 PASS`):
- `platform/istio-system/istiod-asm-managed` (`webhooks=2`), `istio-gateway` (`availableReplicas=1`), `external-secrets` (`availableReplicas=1`)
- `namespace/cloud-boot-app` (`istio.io/rev=asm-managed`), `istio/strict-mtls` (`STRICT`), `istio/authorization-policy` (`<project>.svc.id.goog` principals)
- All 3 pods (`edge-gateway`, `cloud-boot-app`, `audit-service`) `app_ready=True, istio-proxy_ready=True`
- `ClusterSecretStore/gcp-secret-manager` + 4 `ExternalSecret`s `Ready=True`
- Live E2E through `istio-gateway` LB: `GET /healthz` (`200`), HMAC-signed `POST /api/events` (`201`), `GET /api/overview` (`200`, `secret_loaded=True, cloud_boot_ok=True`)
- Negative enforcement probes (using the deployed `audit-service` image with Autopilot-sized requests and a 300s startup wait): `negative/plaintext-reachability` (TCP connects), `negative/plaintext-rejected` (dropped by STRICT mTLS), `negative/unauthorized-identity-403` (HTTP `403` with `RBAC: access denied`)

> [!NOTE]
> **Unverified without a live GKE Autopilot cluster**: Cloud Service Mesh (`asm-managed`) sidecar injection into probe pods, whether the managed sidecar reaches its control plane through the namespace default-deny egress policy, Autopilot/Binary Authorization admission of the probe pod, and real mTLS reset / `403` responses.

View Golden Signals, ESO errors, and Autopilot CPU/memory sizing in the GCP Console under **Monitoring -> Dashboards -> `<project_name>-<environment> Mesh & Autopilot Overview`**.

## 8. Step 4: Clean Up & Idle Teardown
**Codified Script (Recommended — handles LB/STS/PVC cleanup, `gke-csm-*` firewalls, and optional `--full` bucket/project purge):**
```bash
# Daily / Idle teardown (preserves project & tfstate bucket):
./.agent/skills/skill-gcp-troubleshooting/scripts/teardown_gcp_all.sh staging   # or: dev

# Full platform teardown (empties versioned GCS bucket & deletes project):
BILLING_ACCOUNT_ID=<BILLING_ACCOUNT_ID> DEVELOPER_USER_EMAIL=<DEVELOPER_USER_EMAIL> \
  ./.agent/skills/skill-gcp-troubleshooting/scripts/teardown_gcp_all.sh staging --full
```

> [!WARNING]
> Both ways also delete the Cloud SQL instance and its backups. `staging` and `prod` refuse until `database.deletion_protection = false` is applied.

**Manual Teardown (Reference):**
```bash
./bin/pre_destroy_gcp.sh   # Deletes ArgoCD apps, LoadBalancer Services, openbao STS & PVCs
terraform -chdir=workspaces/gcp destroy \
  -var-file=../../config/project.tfvars -var-file=envs/dev.tfvars \
  -var="gcp_project_id=${GCP_PROJECT_ID}" \
  -var="impersonate_service_account=${DEPLOYER_SA}"
```

## Troubleshooting / Common Issues
- **`Unable to connect to the server: dial tcp <GKE_IP>:443: i/o timeout`**: Your workstation IP changed or was omitted from `master_authorized_cidrs`. Re-run `terraform apply` with updated `MY_IP`.
- **`cloud-platform` scope not consented**: Re-run `gcloud auth application-default login` and check **"Select all"** on the OAuth consent page.
- **`Permission denied` impersonating `terraform-deployer`**: Verify `developer_user_email` matches `gcloud auth list` and IAM propagation has settled (~60s).
- **`Quota exceeded` for in-use IP addresses**: Confirm `workspaces/gcp` is destroyed from prior sessions or request a regional IP quota increase in `us-central1`.
- **Autopilot blocks `istio-init` or `istio-cni`**: Use Google-managed Cloud Service Mesh (`values-gcp.yaml` disables self-hosted `istio-base`/`istio-cni`/`istiod`, and `overlays/gcp` sets `istio.io/rev: asm-managed` + `<project>.svc.id.goog` `AuthorizationPolicy` principals).
- **Gateway returns `503 Service Unavailable` under ASM `STRICT` mTLS**: Verify `AuthorizationPolicy` principals use `<GCP_PROJECT_ID>.svc.id.goog/ns/.../sa/...` instead of `cluster.local/ns/.../sa/...`, and wait ~60s for Traffic Director xDS propagation.
- **`istio-gateway` missing on fresh GCP bootstrap (`istio-release.storage.googleapis.com` broken)**: `values-gcp.yaml` disables `istio-base`, `istio-cni`, and `istiod`, but `istio-gateway` still inherits `https://istio-release.storage.googleapis.com/charts` from `gitops-platform/values.yaml`. `bin/verify_deployment.py gcp` inspects the `istio-gateway` ArgoCD Application error when the Deployment is missing and reports this repository only when the Application error names it.
- **`istio-gateway` `ImagePullBackOff` on `docker.io/library/auto:latest`**: `istio-gateway` started before `istiod` webhook was ready to rewrite `image: auto`. Once `istiod` is `Running`, run `kubectl delete pod -n istio-system -l istio=gateway`.
- **`Unable to create private file [/etc/rancher/k3s/k3s.yaml]`**: Export an isolated `KUBECONFIG="${HOME}/.kube/gke-dev.yaml"` before running `get-credentials`.
- **`podman build` `cannot allocate memory` on `COPY .`**: Add `**/.terraform` to `.dockerignore` so multi-hundred-MB Terraform provider binaries are excluded from the build context.
