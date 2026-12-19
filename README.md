# Managed Cloud Infrastructure & 3-Service Mesh

Portable multi-cloud infrastructure (Terraform) + GitOps platform (ArgoCD + Istio + External Secrets Operator + OpenBao/Cloud Secrets) running a 3-service mixed-language mesh (`edge-gateway` Go, `cloud-boot-app` Java, `audit-service` Python) across **Local (`k3s`)**, **AWS (`EKS`)**, and **GCP (`GKE Autopilot`)**.

## Architecture

- **Terraform (Layer 1 — Cloud & Cluster Bootstrap)**:
  - `workspaces/local/`: Bootstraps Istio, ESO, OpenBao (`dev` mode + `openbao-bootstrap` Job; secret values come from `bin/generate_secrets.py` and `config/secrets.json`), `cloud-boot-app` namespace (`istio-injection=enabled`), and ArgoCD `Application`.
  - `workspaces/aws/`: VPC (2-AZ public/private subnets; one NAT in dev, per-AZ NAT in staging/prod), EKS (`1.31`; private endpoint in prod, public endpoint limited to operator CIDRs in dev/staging), IRSA roles, ECR (`edge-gateway`, `cloud-boot-app`, `audit-service`), Secrets Manager secrets, and zero-ingress `t4g.nano` **SSM Bastion**.
  - `workspaces/gcp/`: Required GCP APIs + service identity, VPC + Cloud NAT, KMS, Artifact Registry, Workload Identity, and GKE Autopilot.
- **ArgoCD + Kustomize (Layer 2 — Portable Platform & Workloads)**:
  - `gitops-platform/`: App-of-Apps Helm chart (`istio-base`, `istio-cni`, `istiod`, `istio-gateway`, `gatekeeper`, `external-secrets`, `openbao`, `alloy`, `prometheus`, `jaeger`, `grafana`, `kiali`).
  - `gitops-platform/fleet/apps/base/three-service-mesh/`: Cloud-agnostic Deployments, Services, `ExternalSecret`s (`sync-wave: -1`), `STRICT` mTLS `PeerAuthentication`, `default-deny-all` + per-service `AuthorizationPolicy`, `Gateway`, `VirtualService`.
  - `gitops-platform/fleet/apps/overlays/{local,aws,gcp}/`: Swaps only container registry + `ClusterSecretStore` (`openbao-local`, `aws-secrets-manager`, `gcp-secret-manager`).
  - `gitops-platform/fleet/apps/components/postgres/`: One PostgreSQL pod for the `local` and `aws` (dev) overlays; no backups or failover.
  - `gitops-platform/fleet/apps/addons/`: Gatekeeper (`K8sRequiredNonRoot`, `deny`) and mesh tracing settings.
- **T-Shirt Sizing (`small` | `medium` | `large`)**:
  - **Terraform (`cluster_size`)**: `small` (`1-3` `t3.medium`), `medium` (`2-6` `t3.large`), `large` (`3-10` `m6i.xlarge`).
  - **Kustomize (`components/sizes/`)**: `small` (`1` replica), `medium` (`2` replicas + PDB), `large` (`3` replicas + PDB + HPA `3..10`).
  - **Crossplane v2 (`crossplane/`)**: `XThreeServiceMesh` XRD + Pipeline Mode Compositions (`local`, `aws`, `gcp`) + `ThreeServiceMesh` Claims (`small`/`medium`/`large`).

## Prerequisites
- `terraform >= 1.5.0` (`>= 1.7.0` for `workspaces/local-platform`), `kubectl`, `helm`, `tflint`, `jq`, `htpasswd` (local Kargo vars), `python3`, `go >= 1.22`, `podman` (local image builds)
- Cloud CLIs when deploying to cloud: `aws` + `session-manager-plugin` (AWS), `gcloud` (GCP)

## Usage

### 1. Local (`k3s`) End-to-End
The cluster itself and its shared platform are described in [docs/local_cluster.md](docs/local_cluster.md).

```bash
# Build and push local images to cluster registry (localhost:5000)
make -C apps/edge-gateway image push
make -C apps/audit-service image push

# Istio charts come from the GitHub release
bin/fetch_istio_charts.sh

# Bootstrap Istio, ESO, OpenBao, and ArgoCD Application via Terraform
# ArgoCD is installed by workspaces/local-platform (see docs/local_cluster.md); leave install_argocd false
terraform -chdir=workspaces/local init
terraform -chdir=workspaces/local plan -out=tfplan
terraform -chdir=workspaces/local apply tfplan

# Generate secrets and deploy the services
python3 bin/generate_secrets.py local     # random values into the local OpenBao
kubectl apply -k gitops-platform/fleet/apps/overlays/local

# Verify the post-deployment checks (platform, sidecars, STRICT mTLS, ESO, E2E HTTP)
python3 bin/verify_deployment.py local
```

The data API signs in as `user` with the generated password:
```bash
kubectl get secret cloud-boot-app-secrets -n cloud-boot-app -o jsonpath='{.data.SPRING_SECURITY_USER_PASSWORD}' | base64 -d; echo
```

#### GitHub access for the local ArgoCD application
This repository is public, so ArgoCD does not need a credential to pull from it. If you fork it privately, create a [fine-grained token](https://github.com/settings/personal-access-tokens/new) limited to your repository with **Contents: Read-only**, then paste it at the silent prompt:
```bash
read -rs GITHUB_TOKEN && printf '%s' "$GITHUB_TOKEN" | kubectl create secret generic managed-cloud-infra-repo -n argocd \
  --from-literal=type=git --from-literal=url=https://github.com/rb1whitney/managed-cloud-infra.git \
  --from-literal=username=x-access-token --from-file=password=/dev/stdin && unset GITHUB_TOKEN
kubectl label secret managed-cloud-infra-repo -n argocd argocd.argoproj.io/secret-type=repository
```
> ArgoCD deploys the repository's default branch and undoes manual changes. Until your changes are pushed and merged there, it will overwrite what `kubectl apply -k` installed.

### 2. AWS (`EKS` Private + SSM Bastion)
```bash
terraform -chdir=workspaces/aws init
terraform -chdir=workspaces/aws plan -var-file=envs/dev.tfvars -out=tfplan
terraform -chdir=workspaces/aws apply tfplan

# Render ECR account ID & EKS endpoint into GitOps overlays
export AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export EKS_CLUSTER_ENDPOINT=$(terraform -chdir=workspaces/aws output -raw cluster_endpoint)
./bin/render_cloud_overlays.sh

# Connect to private EKS cluster via SSM Bastion (no SSH port 22)
aws ssm start-session --target $(terraform -chdir=workspaces/aws output -raw ssm_bastion_instance_id)

# Inside SSM session or port-forward tunnel: verify post-deployment
python3 bin/verify_deployment.py aws
```

### 3. GCP (`GKE Autopilot` + Keyless SA Impersonation)
```bash
# Step A: One-time project, billing budget, GCS state bucket, and terraform-deployer SA
gcloud auth login && gcloud auth application-default login
terraform -chdir=workspaces/gcp-bootstrap init
terraform -chdir=workspaces/gcp-bootstrap apply \
  -var="billing_account_id=<BILLING_ID>" \
  -var="developer_user_email=<YOUR_EMAIL>"

# Step B: Deploy GKE Autopilot workspace impersonating terraform-deployer (no JSON keys)
terraform -chdir=workspaces/gcp init \
  -backend-config="bucket=$(terraform -chdir=workspaces/gcp-bootstrap output -raw state_bucket_name)" \
  -backend-config="prefix=platform/dev" \
  -backend-config="impersonate_service_account=$(terraform -chdir=workspaces/gcp-bootstrap output -raw deployer_service_account_email)"
terraform -chdir=workspaces/gcp plan -var-file=envs/dev.tfvars -out=tfplan
terraform -chdir=workspaces/gcp apply tfplan

export GCP_PROJECT_ID=$(grep gcp_project_id workspaces/gcp/envs/dev.tfvars | cut -d'"' -f2)
export GKE_CLUSTER_ENDPOINT="https://$(terraform -chdir=workspaces/gcp output -raw cluster_endpoint)"
./bin/render_cloud_overlays.sh

# Verify post-deployment
python3 bin/verify_deployment.py gcp
```

### 4. Running Tests & Validation Locally
```bash
# Go & Python service unit tests
(cd apps/edge-gateway && go vet ./... && go test -race -v ./...)
(cd apps/audit-service && python3 -m unittest discover -s tests -v)

# Post-deployment verifier and local platform tests
python3 -m unittest tests/test_verify_deployment.py -v
python3 -m unittest tests/test_local_platform.py -v

# Terraform, Kustomize & script validation
bin/fetch_istio_charts.sh
terraform -chdir=workspaces/aws validate && tflint --chdir=modules/aws
terraform -chdir=workspaces/gcp validate && tflint --chdir=modules/gcp
terraform -chdir=workspaces/local validate && tflint --chdir=workspaces/local
terraform -chdir=workspaces/local-platform validate && tflint --chdir=workspaces/local-platform
kubectl kustomize workspaces/local-platform/manifests > /dev/null
kubectl kustomize gitops-platform/fleet/apps/overlays/local > /dev/null
kubectl kustomize gitops-platform/fleet/apps/overlays/aws > /dev/null
kubectl kustomize gitops-platform/fleet/apps/overlays/gcp > /dev/null
shellcheck bin/seed_local_platform.sh
```

## Status and Known Gaps

This is a learning platform built on a GCP Free Trial and an AWS Free plan, not a production reference. Each environment was deployed, verified with `bin/verify_deployment.py`, and torn down. The gaps below are known and open:

**Security**
- **Public control planes in dev/staging.** GKE and EKS API endpoints are reachable from the internet, limited to operator CIDRs (`/24` or narrower; `0.0.0.0/0` is rejected). Only `prod.tfvars` makes them private, and the SSM bastion is off outside prod.
- **Plain-HTTP gateway on GCP.** The base Istio `Gateway` listens on HTTP; only the AWS overlays add HTTPS, with a self-signed certificate.
- **Crossplane has broad Secret access.** It runs with the chart's default RBAC, which can read Secrets cluster-wide.
- **No admission policy or in-cluster vault on GCP staging.** Gatekeeper, OpenBao, Crossplane and the self-hosted observability stack are disabled in `values-gcp-staging.yaml` to fit the Free Trial's two-node SSD quota (self-hosted Istio is replaced by Google's managed mesh).
- **Accepted scanner findings.** `.trivyignore.yaml` lists each Trivy exception with its reason and expiry date.

**Reliability**
- **Not tested:** node drain, zone failure, sustained load, and AWS staging.
- **Single NAT gateway in AWS dev.** If that zone fails, all outbound traffic stops.
- **PostgreSQL in dev is a single pod** with no backups or failover.

**Portability**
- **Rendered values are placeholders.** `AWS_ACCOUNT_ID`, `GCP_PROJECT_ID` and the cluster endpoints are filled in at deploy time by `bin/render_cloud_overlays.sh`; never commit the rendered files (`tests/test_public_release_hygiene.py` enforces this). Feeding them straight from Terraform outputs is not done yet.
- **Mesh policy is per cloud.** GCP's managed mesh uses the `PROJECT_ID.svc.id.goog` trust domain, so `AuthorizationPolicy` principals differ from the `cluster.local` used locally and on AWS.

## License
MIT
