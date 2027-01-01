# Getting Started: Dev Kubernetes Platform on AWS (EKS)

> [!NOTE]
> Steps 1 to 5 were run for `dev` on 2026-11-27: 19/19 checks passed, then teardown removed all 90 platform resources. **The staging section has never been run**, and the guide has not been replayed from an empty account.

## 1. Overview & Architecture Summary
This guide deploys a development Kubernetes platform on AWS using a two-tier Terraform workflow (`workspaces/aws-bootstrap` + `workspaces/aws`) and GitOps (ArgoCD + Kustomize). It runs a three-service Istio mesh (`edge-gateway` Go, `cloud-boot-app` Java, `audit-service` Python) with `STRICT` mTLS, and External Secrets Operator (ESO) pulling credentials from AWS Secrets Manager through IRSA. Design detail: [aws_architecture.md](aws_architecture.md).

```mermaid
flowchart LR
    Dev["aws login"] -->|AssumeRole| SA["terraform-deployer"]
    SA --> State["S3 state + lock file"]
    SA --> VPC["VPC + NAT"]
    subgraph EKS["EKS 1.36 managed nodes (private subnets)"]
        Istio["istio-cni + istiod + gateway"]
        ESO["External Secrets Operator"]
        Apps["edge-gateway -> cloud-boot-app + audit-service"]
    end
    VPC --> EKS
    NLB["NLB (your IP only)"] --> Istio
    ESO -->|IRSA| SM["Secrets Manager"]
```

## 2. Objectives (What You Will Build)
- A `$50/month` budget with email alerts at 25%, 50%, 100% and 80% forecast.
- A keyless Terraform workflow: temporary sign-in credentials, then a deployer role.
- A private-node EKS cluster with KMS-encrypted secrets, ECR, one NAT gateway and a Network Load Balancer.
- A verified three-service mesh with Secrets Manager synchronisation.
- A combined architecture graph of the repository, the cluster and the AWS account.

| Step | Time (observed on `dev`) |
| :--- | :--- |
| Bootstrap | about 2 minutes |
| Platform `apply` | 12 minutes |
| Images, secrets, platform, app | about 15 minutes |

## 3. Cost & Free Plan Safeguards
> [!WARNING]
> **A running `dev` cluster costs an estimated $0.37/hour (about $9/day).** The EKS control plane, nodes, NAT gateway and load balancer bill while idle. Destroy at the end of each session.

> [!NOTE]
> A new project may start with `$100` of credits and can earn more through starter activities. Check at any time:
> `aws freetier get-account-plan-state`

- **Budget alerts** (`workspaces/aws-bootstrap`) track spend **before** credits, so they fire while credits are paying.
- **Instance types:** only [Free Tier eligible types](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ec2-free-tier-usage.html) launch on the free plan. The platform uses `m7i-flex.large`.
- **Region:** create everything in your project Region (this guide: `us-east-2`). [Project policies](https://docs.aws.amazon.com/accounts/latest/reference/scps-and-rcps-for-projects.html) deny others.
- **Do not** enable IAM Identity Center, create console IAM users or create access keys. None are needed.

## 4. Before You Begin (Prerequisites)

| Tool / Permission | Requirement | Purpose |
| :--- | :--- | :--- |
| AWS account | Created with "Sign up for AWS (new)"; you can open [settings.aws.com](https://settings.aws.com/) | Project and billing |
| AWS CLI | `>= 2.32` | `aws login` |
| `terraform` | `>= 1.11` (S3 `use_lockfile`). With `tfenv`: `tfenv install 1.17.2 && tfenv use 1.17.2` | Provisioning |
| `kubectl` | `1.35` to `1.37` | Cluster verification |
| `helm` | `3.16+` | ArgoCD and platform charts |
| `podman` or `docker` | recent | Build and push images |
| `python3` | `>= 3.10` | Verifier; graph tools need `tree_sitter` bindings (`/usr/bin/python3`) |
| `openssl`, `curl` | any | Secret generation, checks |

Commands run from `projects/managed-cloud-infra` unless stated.

### 4.1 Sign in
A browser that already holds a different AWS session will silently pick it. Use a **private window**:

1. In a private window open <https://settings.aws.com/>, sign in the way you signed up, and open your project's console.
2. In the terminal:
```bash
aws configure set region us-east-2 --profile mci-login
aws logout --profile mci-login
aws login --remote --region us-east-2 --profile mci-login
```
3. Paste the URL into **that private window**, choose your project, and paste the returned code into the terminal.
4. Create the bridge profile Terraform uses:
```bash
aws configure set credential_process "aws configure export-credentials --profile mci-login --format process" --profile mci
aws configure set region us-east-2 --profile mci
export AWS_PROFILE=mci
aws sts get-caller-identity --query Arn --output text
```

> [!IMPORTANT]
> Expect `arn:aws:sts::<ACCOUNT_ID>:assumed-role/AccountFullAccessRole/...`. If it ends in `:root` or shows another account, stop and sign in again.

Sessions last up to 12 hours; repeat step 2 when commands report expired credentials.

### 4.2 Preflight (read-only)
```bash
aws freetier get-account-plan-state
aws ec2 describe-instance-types --filters Name=free-tier-eligible,Values=true \
  --query 'InstanceTypes[].InstanceType' --output text          # must include m7i-flex.large
aws service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A \
  --query 'Quota.Value'                                          # vCPUs: dev 4-6, staging 6-8
aws eks describe-cluster-versions \
  --query "clusterVersions[?clusterVersion=='1.36'].versionStatus" --output text   # STANDARD_SUPPORT
aws iam get-role --role-name AccountFullAccessRole --query Role.Arn --output text
```

## 5. Step 1: Bootstrap Identity & Remote State (One-Time Setup)
> [!IMPORTANT]
> Run once. It creates the budget, the versioned state bucket and the `terraform-deployer` role. Its state is a **local file** (`workspaces/aws-bootstrap/terraform.tfstate`): keep it.

```bash
export DEVELOPER_ARN=$(aws iam get-role --role-name AccountFullAccessRole --query Role.Arn --output text)
terraform -chdir=workspaces/aws-bootstrap init
terraform -chdir=workspaces/aws-bootstrap plan -var-file=../../config/project.tfvars \
  -var="developer_principal_arn=${DEVELOPER_ARN}" \
  -var="notification_email=<ALERT_EMAIL>" -out=tfplan
terraform -chdir=workspaces/aws-bootstrap apply tfplan
```
Expect `10 added`.

Create the deployer profile:
```bash
export STATE_BUCKET=$(terraform -chdir=workspaces/aws-bootstrap output -raw state_bucket_name)
aws configure set role_arn "$(terraform -chdir=workspaces/aws-bootstrap output -raw deployer_role_arn)" --profile mci-deployer
aws configure set source_profile mci --profile mci-deployer
aws configure set region us-east-2 --profile mci-deployer
```

## 6. Step 2: Deploy Platform Infrastructure

### 6.1 Session variables
Set these **once per shell**. Everything below depends on them.
```bash
export ENV=dev                 # dev | staging
export AWS_REGION=us-east-2
export AWS_PROFILE=mci-deployer
export STATE_BUCKET=$(terraform -chdir=workspaces/aws-bootstrap output -raw state_bucket_name)
export ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export MY_IP="$(curl -fsS https://checkip.amazonaws.com)/32"
export KUBECONFIG="${HOME}/.kube/eks-${ENV}.yaml"
```

### 6.2 Terraform
Names are set in two files and nowhere else: `config/project.tfvars` (project name) and `workspaces/aws/envs/<env>.tfvars` (region, size, services, image tag). The scripts below read them back from the Terraform output `deployment`; see [configuration](configuration.md).

```bash
terraform -chdir=workspaces/aws init -reconfigure \
  -backend-config="bucket=${STATE_BUCKET}" \
  -backend-config="key=platform/${ENV}/terraform.tfstate" \
  -backend-config="region=${AWS_REGION}"

terraform -chdir=workspaces/aws plan -var-file=../../config/project.tfvars -var-file="envs/${ENV}.tfvars" \
  -var="eks_endpoint_public_cidrs=[\"${MY_IP}\"]" -out="${ENV}.tfplan"
```
Read the plan before applying:
- `dev` should be about **90** resources to add. (The first run added 66, then the rest in the same session; a from-scratch run of the fixed code has not been done.)
- Node type `m7i-flex.large`; NAT gateways 1 (dev) or 2 (staging).
- `public_access_cidrs` contains only your IP.

```bash
terraform -chdir=workspaces/aws apply "${ENV}.tfplan"
names=$(python3 bin/deployment.py aws) && eval "${names}"     # CLUSTER_NAME, REGION, REGISTRY, SERVICES and the rest
aws eks update-kubeconfig --name "${CLUSTER_NAME}" --region "${REGION}" --profile mci-deployer
kubectl get nodes -L topology.kubernetes.io/zone     # 2 Ready (dev), different zones
```

### 6.3 Build and push images
```bash
aws ecr get-login-password --region "${REGION}" | podman login --username AWS --password-stdin "${REGISTRY%%/*}"

# ../cloud-boot-app must be on an up-to-date master: older code has no PostgreSQL driver
# Ensure ../cloud-boot-app/.dockerignore excludes **/.terraform to avoid build-context OOM
for svc in $(python3 bin/deployment.py aws services); do
  context="apps/${svc}"; [ -d "${context}" ] || context="../${svc}"
  podman build -t "${REGISTRY}/${svc}:${IMAGE_TAG}" "${context}" && podman push "${REGISTRY}/${svc}:${IMAGE_TAG}"
done
```
Tags are immutable: to push a rebuild, set a new `image_tag` in the tfvars file and apply it.

### 6.4 Seed secrets
`bin/generate_secrets.py` draws random values from the rules in `config/secrets.json` and sends them to Secrets Manager on standard input, never to disk or Terraform state.
```bash
python3 bin/generate_secrets.py aws --dry-run                  # names, rules and strength
python3 bin/generate_secrets.py aws --only edge-gateway --only cloud-boot-app --only audit-service
```
To change what a value looks like, edit its rule and preview it before storing anything:
```bash
python3 bin/generate_secrets.py --sample api-key        # example only, stored nowhere
```
A rule takes `alphabet` and `length`, or a `format` such as `"app_{upper:4}-{any:28}"`. The script's header lists every setting.

Then give the database its password. Until this runs, `cloud-boot-app` cannot log in:
```bash
python3 bin/set_database_password.py aws
```
A stored value is kept, and keys newly added to `config/secrets.json` are added beside it. Replace one with `--rotate <secret>`. After rotating `cloud-boot-app`, run `bin/set_database_password.py` again and restart the app.

### 6.5 Platform (ArgoCD + charts)
Grafana reads its admin password from a cluster Secret that must exist first:
```bash
python3 bin/generate_secrets.py aws --only grafana-admin     # needs the cluster context
```
```bash
kubectl apply -f gitops-platform/aws-cluster/storageclass.yaml     # gp3 default, or volumes stay Pending
export ALLOWED_CIDR="${MY_IP}"
./bin/render_platform_values.sh aws > "${HOME}/.kube/mci-${ENV}-values.yaml"

helm repo add argo https://argoproj.github.io/argo-helm && helm repo update
helm upgrade --install argocd argo/argo-cd -n argocd --create-namespace --set server.service.type=ClusterIP --wait

values=(-f gitops-platform/values.yaml)
for file in $(python3 bin/deployment.py aws platform_values_files); do values+=(-f "gitops-platform/${file}"); done
values+=(-f "${HOME}/.kube/mci-${ENV}-values.yaml")
helm template gitops-platform ./gitops-platform "${values[@]}" | kubectl apply -f -

for target in kube-system/aws-load-balancer-controller istio-system/istiod \
              external-secrets/external-secrets-webhook external-secrets/external-secrets; do
  kubectl wait --for=create "deployment/${target#*/}" -n "${target%/*}" --timeout=300s
  kubectl rollout status "deployment/${target#*/}" -n "${target%/*}" --timeout=300s
done

# The gateway pod usually starts before istiod can inject it (ImagePullBackOff on "auto")
kubectl delete pod -n istio-system -l istio=gateway
kubectl rollout status deployment/istio-gateway -n istio-system --timeout=180s
kubectl get applications -n argocd
```
All applications should be `Healthy` (OpenBao stays `Progressing` until 6.8). `istio-base` and `istiod` stay `OutOfSync` (webhooks edited at runtime).

### 6.6 Application
```bash
bin/render_overlay.py aws | kubectl apply -f -
kubectl rollout status deploy -n cloud-boot-app --timeout=300s
```
> [!IMPORTANT]
> Do not apply `overlays/aws` directly: this public repository holds only example values. For ArgoCD, commit the output of `bin/render_overlay.py` to a repository you own; see [configuration](configuration.md#argocd).

### 6.7 HTTPS certificate
The platform has no domain, so the gateway uses a self-signed certificate for the load balancer name. Run once the load balancer has a hostname:
```bash
export GW=$(kubectl get svc istio-gateway -n istio-system -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
GATEWAY_HOST="${GW}" ./bin/seed_gateway_cert.sh
kubectl wait --for=condition=Ready externalsecret/gateway-tls -n istio-system --timeout=300s
```
It expires after 30 days. A rebuilt load balancer has a new name: run it again.

### 6.8 OpenBao
```bash
kubectl wait --for=jsonpath='{.status.phase}'=Running pod/openbao-0 -n openbao --timeout=300s
./bin/init_openbao.sh                                  # safe to repeat
kubectl exec -n openbao openbao-0 -- bao status        # Initialized true, Sealed false
```
Never print or copy the init secret unless you are recovering.

### 6.9 Crossplane
```bash
kubectl apply -f crossplane/setup/packages.yaml
kubectl wait --for=condition=Healthy function.pkg.crossplane.io/function-patch-and-transform \
  provider.pkg.crossplane.io/provider-kubernetes --timeout=400s
kubectl apply -f crossplane/setup/provider-config.yaml -f crossplane/apis/xthreeservicemesh.yaml
kubectl wait --for=condition=Established xrd/xthreeservicemeshes.platform.managed-cloud.io --timeout=180s
kubectl apply -f crossplane/compositions/composition-local.yaml -f crossplane/compositions/composition-aws.yaml
kubectl apply -f crossplane/examples/claim-aws-profile.yaml
kubectl get threeservicemesh -n cloud-boot-app         # SYNCED True, READY True
```
> [!WARNING]
> Do not apply `crossplane/examples/claim-aws.yaml` as it is: its `repoURL` and `path` are examples. Point them at your own rendered manifests first.

### 6.10 Gatekeeper policy and mesh tracing
```bash
kubectl apply -f gitops-platform/fleet/apps/addons/gatekeeper-policy.yaml   # may need a second run once the CRD exists
kubectl apply -f gitops-platform/fleet/apps/addons/mesh-telemetry.yaml
```
The policy denies. Confirm it, using a server-side dry run that creates nothing:
```bash
kubectl create deployment root-test --image=nginx -n cloud-boot-app --dry-run=server   # expect: denied
```

### 6.10.1 Mesh dashboards
Run each port-forward in its own terminal, after sending a few requests (section 7):
```bash
kubectl port-forward -n istio-system svc/kiali 20001:20001      # http://localhost:20001
kubectl port-forward -n monitoring svc/grafana 3000:80          # http://localhost:3000, folder Istio
kubectl port-forward -n monitoring svc/jaeger 16686:16686       # http://localhost:16686
```
Sign in to Kiali with a short-lived token, and to Grafana as `admin`:
```bash
kubectl create token kiali -n istio-system
kubectl get secret grafana-admin -n monitoring -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

### 6.11 Alarm email
Alarms notify an SNS topic that has no subscriber yet. Add your address, then click the link AWS emails you:
```bash
aws sns subscribe --region "${AWS_REGION}" --protocol email --notification-endpoint <ALERT_EMAIL> \
  --topic-arn "$(terraform -chdir=workspaces/aws output -raw alerts_topic_arn)"
```
The subscription is removed with the topic on teardown. Keep addresses out of committed files.

## 7. Step 3: Verification & Smoke Tests
```bash
kubectl get pods,externalsecrets -n cloud-boot-app        # 2/2 Running, SecretSynced
kubectl get clustersecretstore                            # aws-secrets-manager Valid
python3 bin/verify_deployment.py aws                      # ALL 19 POST-DEPLOYMENT CHECKS PASSED
```
The verifier falls back to `kubectl port-forward` if the load balancer is not ready, so test the NLB directly too (DNS takes a few minutes):
```bash
export GW=$(kubectl get svc istio-gateway -n istio-system -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl -fsS --retry 20 --retry-delay 10 --retry-all-errors "http://${GW}/healthz"
curl -fsS "http://${GW}/api/overview"
```
HTTPS, trusting only the certificate you just created:
```bash
curl -fsS --cacert "${HOME}/.kube/mci-${ENV}-gateway.crt" "https://${GW}/api/overview"
```
`cloud_boot.status` should be `UP`.

Expected `verify_deployment.py aws` coverage (19 checks):
- Platform: `istiod`, `istio-gateway`, `external-secrets` available
- Namespace injection, `STRICT` mTLS, `AuthorizationPolicy`
- Three pods, each with app and `istio-proxy` ready
- `ClusterSecretStore/aws-secrets-manager` and three `ExternalSecret`s ready
- Live requests: `GET /healthz`, signed `POST /api/events`, `GET /api/overview`

### 7.1 Prove the mesh rejects traffic
```bash
URL=http://audit-service.cloud-boot-app.svc.cluster.local:8000/healthz
# Outside the mesh: expect "Connection reset by peer"
kubectl run mesh-probe -n default --image=docker.io/curlimages/curl:8.11.1 --restart=Never --rm -i --quiet \
  --command -- curl -sS --max-time 10 "$URL"
# Inside the mesh with an unlisted identity: expect "RBAC: access denied"
kubectl run mesh-probe -n cloud-boot-app --image=docker.io/curlimages/curl:8.11.1 --restart=Never --command -- sleep 120
kubectl wait --for=condition=Ready pod/mesh-probe -n cloud-boot-app --timeout=90s
kubectl exec -n cloud-boot-app mesh-probe -c mesh-probe -- curl -sS --max-time 10 "$URL"
kubectl delete pod mesh-probe -n cloud-boot-app
```

### 7.2 Egress control and rate limit
```bash
kubectl run mesh-probe -n cloud-boot-app --image=docker.io/curlimages/curl:8.11.1 --restart=Never --command -- sleep 120
kubectl wait --for=condition=Ready pod/mesh-probe -n cloud-boot-app --timeout=90s
kubectl exec -n cloud-boot-app mesh-probe -c mesh-probe -- curl -sS --max-time 8 https://example.com   # must fail
kubectl delete pod mesh-probe -n cloud-boot-app
# Rate limit: send a parallel burst; a slow loop will not trigger it. Expect a mix of 200 and 429
seq 1 250 | xargs -P 25 -I{} curl -s -o /dev/null -w '%{http_code}\n' \
  --cacert "${HOME}/.kube/mci-${ENV}-gateway.crt" "https://${GW}/healthz" | sort | uniq -c
```
Wait a minute afterwards, or the verifier will receive `429`.

### 7.3 Telemetry
```bash
kubectl rollout status daemonset -n amazon-cloudwatch
aws logs describe-log-streams --log-group-name "/aws/eks/${CLUSTER_NAME}/application" --query 'length(logStreams)'
aws cloudwatch describe-alarms --alarm-name-prefix "${CLUSTER_NAME}" --query 'MetricAlarms[].[AlarmName,StateValue]' --output text
```
Prove the memory alarm (fires within about 2 minutes, clears afterwards):
```bash
kubectl run oom-test -n default --image=docker.io/library/busybox:1.37 --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"oom-test","image":"docker.io/library/busybox:1.37","command":["tail","/dev/zero"],"resources":{"limits":{"memory":"32Mi"}}}]}}'
kubectl delete pod oom-test -n default
aws cloudwatch describe-alarm-history --alarm-name "${CLUSTER_NAME}-k8s_oom_events" --history-item-type StateUpdate --max-items 3
```
Delete the pod only after it shows `OOMKilled`.

## 8. Step 4: Build the Architecture Graph
Run while the cluster is up, from the **repository root** (`Programming-Work`):
```bash
SC=.agent/skills/skill-code-map/scripts
MCI=projects/managed-cloud-infra

# 1. Live Kubernetes + repository graph (Secrets and ConfigMaps are never listed)
/usr/bin/python3 $SC/k8s_graphify_extract.py -A --kubeconfig "${KUBECONFIG}" \
  --manifests $MCI/gitops-platform --merge-with $MCI/graphify-out/graph.json \
  --out $MCI/graphify-out/aws-k8s-${ENV}.json

# 2. AWS resources, bridged to Kubernetes
/usr/bin/python3 $SC/aws_catalog.py --region "${AWS_REGION}" --profile mci-deployer \
  --role-prefix "${PROJECT_NAME}" \
  --merge-with $MCI/graphify-out/aws-k8s-${ENV}.json --out $MCI/graphify-out/aws-unified-${ENV}.json
```
`aws_catalog.py` exit codes: `0` complete, `1` partial (failed calls listed under `graph.incomplete`), `2` credentials unusable.

### 8.1 Questions to ask it
```bash
Q="/usr/bin/python3 $SC/semantic_query.py --graph $MCI/graphify-out/aws-unified-${ENV}.json"
$Q impact aws:secret/${STORE_PREFIX}/edge-gateway       # who depends on this secret
$Q impact aws:ecr-repository/${REGISTRY#*/}/edge-gateway
$Q lineage "eks-cluster/${CLUSTER_NAME}" --depth 2 --mermaid       # diagram
$Q query terraform-deployer
```
Expected for the first command: `ExternalSecret`, Kubernetes `Secret`, `Deployment`, `ReplicaSet`, `Pod`, `Service`, `VirtualService`.

> [!WARNING]
> `graphify-out/aws-*.json` contains account IDs and ARNs. It is ignored by Git; do not commit or share it.

## 9. Step 5: Clean Up & Idle Teardown
> [!WARNING]
> `pre_destroy_aws.sh` deletes the ArgoCD applications, the gateway Service and **all PVCs and their data** in `cloud-boot-app` and `openbao`. It refuses to run if the `kubectl` context is not `${CLUSTER_NAME}`.

> [!WARNING]
> The destroy below also deletes the RDS instance. `dev` and `staging` keep no final snapshot. `staging` and `prod` refuse to be destroyed until `database.deletion_protection = false` is applied.

**Daily / idle teardown** (keeps bootstrap):
```bash
export ENV KUBECONFIG    # from section 6; the script stops if ENV is not the environment Terraform is on
./bin/pre_destroy_aws.sh
terraform -chdir=workspaces/aws plan -destroy -var-file=../../config/project.tfvars -var-file="envs/${ENV}.tfvars" \
  -var="eks_endpoint_public_cidrs=[\"${MY_IP}\"]" -out="${ENV}-destroy.tfplan"
terraform -chdir=workspaces/aws apply "${ENV}-destroy.tfplan"
```
Confirm nothing billable remains:
```bash
aws eks list-clusters
aws rds describe-db-instances --query 'DBInstances[].DBInstanceIdentifier'
aws ec2 describe-nat-gateways --filter Name=state,Values=available --query 'NatGateways[].NatGatewayId'
aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'
aws ec2 describe-addresses --query 'Addresses[].PublicIp'
aws ec2 describe-volumes --filters Name=status,Values=available --query 'Volumes[].VolumeId'
aws logs describe-log-groups --query 'logGroups[].logGroupName'
aws cloudwatch describe-alarms --query 'MetricAlarms[].AlarmName'
```
On `dev` the destroy took about 11 minutes and left no clusters, instances, NAT gateways, load balancers, addresses, volumes or log groups. The two KMS keys are scheduled for deletion (7 days) rather than removed at once.

**Full teardown** (bootstrap too): the state bucket is versioned and has no `force_destroy`, so empty all object versions first, then `terraform -chdir=workspaces/aws-bootstrap destroy` with the same `-var` values as section 5. Rarely worth it: bootstrap costs close to nothing and holds the budget alerts.

## 10. Staging (HA) — not yet run
Destroy `dev` first (credits and vCPUs). Then repeat sections 6 to 9 with:
```bash
export ENV=staging
export KUBECONFIG="${HOME}/.kube/eks-staging.yaml"
```
Expect 3 nodes, 2 NAT gateways and 2 replicas per service. Estimated $0.52/hour, so keep it only long enough to test:
```bash
kubectl get pods -n cloud-boot-app -o wide            # replicas on different zones
node=$(kubectl get pod -n cloud-boot-app -l app=edge-gateway -o jsonpath='{.items[0].spec.nodeName}')
kubectl drain "${node}" --ignore-daemonsets --delete-emptydir-data
python3 bin/verify_deployment.py aws                   # service must still answer
kubectl uncordon "${node}"
```

## Troubleshooting / Common Issues

**Observed on `dev`**
- **`get-caller-identity` shows `:root` or another account:** the browser reused a session. Section 4.1.
- **`Failed to download module` on `terraform init`:** transient; run `init` again.
- **`kubectl`: `the server has asked for the client to provide credentials`:** no access entry for your role. Check `aws eks list-access-entries --cluster-name "${CLUSTER_NAME}"`; `modules/aws/access.tf` must be applied.
- **`istio-gateway` `ImagePullBackOff` on `auto`:** started before `istiod`; delete the pod.
- **`cloud_boot.status_code: 401` or overview `502`:** the `cloud-boot-app` image predates the health rule in `SecurityConfig.java`; rebuild and push a new tag.
- **No kernel or OOM records:** the Fluent Bit systemd input needs `Path /var/log/journal`.
- **`429` responses:** the local rate limit (100 per minute per pod); wait and retry.
- **A service cannot reach an external host:** egress is `REGISTRY_ONLY`; add a `ServiceEntry`.
- **`openbao-0` `0/1`:** not initialised (6.8). **PVC `Pending`:** apply the storage class.
- **Applications `istiod` / gateway `Degraded`:** autoscalers cannot read metrics; check the `metrics-server` add-on.
- **`explicit deny in a service control policy`:** wrong Region, or a call the project blocks (for example `iam:ListAccountAliases`, console IAM users).

**Expected, not yet observed**

| Symptom | Likely cause and fix |
| :--- | :--- |
| `Unsupported argument: use_lockfile` | Terraform older than 1.11 |
| Node group `CREATE_FAILED`, "not eligible for Free Tier" | Instance type outside the eligible list |
| `kubectl` times out | Your IP changed: re-run 6.1 and 6.2, then 6.5 for the load balancer CIDR |
| Load balancer unreachable | `ALLOWED_CIDR` stale, or DNS still propagating |
| `EXTERNAL-IP` stays `<pending>` | Load balancer controller not ready; check its logs |
| `ExternalSecret` `SecretSyncedError` | Value not seeded, or wrong `ENV` |
| VPC delete hangs | Leftover load balancer, network interface or security group |
| `ResourceAlreadyExistsException` on the log group | EKS recreated it during destroy; delete it, re-apply |
| `AccessDenied` on `iam:*` as deployer | A resource name outside the `<project_name>-*` prefix |
| Commands fail after some hours | Session expired; sign in again |
