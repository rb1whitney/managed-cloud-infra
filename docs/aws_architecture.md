# AWS Architecture: Portable 3-Service Istio Mesh & GitOps Platform on EKS

> [!NOTE]
> **Status 2026-11-27:** `dev` is deployed and verified (19/19 post-deployment checks, live graph extracted). `staging` is coded and rendered offline but **never deployed**. `dev` was torn down the same day (90 resources destroyed). Procedure: [aws_getting_started.md](aws_getting_started.md).

## 1. Executive Overview & Design Principles
This document specifies the AWS architecture for `managed-cloud-infra`: a Kubernetes platform running three microservices (`edge-gateway` in Go, `cloud-boot-app` in Java/Spring Boot, `audit-service` in Python) behind Istio `STRICT` mTLS, with External Secrets Operator (ESO) reading AWS Secrets Manager and ArgoCD installing the platform charts.

1. **Two-tier IaC:** `workspaces/aws-bootstrap` owns the permanent pieces (budget, state bucket, deployer role). `workspaces/aws` owns disposable per-environment infrastructure.
2. **No long-lived keys:** `aws login` issues temporary credentials, Terraform assumes `terraform-deployer`, pods use IAM Roles for Service Accounts (IRSA). No access keys or IAM users exist for this platform.
3. **Cloud-neutral workload base:** `gitops-platform/fleet/apps/base/three-service-mesh/` has no AWS settings. Only `clouds/aws` and `values-aws*.yaml` do; names come from tfvars ([configuration](configuration.md)).
4. **Credit-aware:** Free-plan eligible instance types, one NAT gateway in dev, destroy between sessions.

### Account model
This is an account from **Sign up for AWS (new)**: a *project* managed at `settings.aws.com`, with no root user.

| Constraint | Effect on this design |
| :--- | :--- |
| One project Region (`us-east-2`) | AWS-managed service control policies (SCPs) deny other Regions |
| Human identity is `role/managed/AccountFullAccessRole` | It is the only principal trusted to assume `terraform-deployer` |
| Console IAM users blocked | Not needed |
| `ec2:CreateFleet` denied | Karpenter cannot be used; `enable_karpenter = false` |
| `iam:ListAccountAliases` denied | Tools must not use it to test credentials |
| Resource control policy limits `sts` to the organization | IRSA still works (confirmed). External OIDC federation (CI) is **untested** |

---

## 2. End-to-End Architecture & Traffic Flows

```mermaid
flowchart TD
    Dev["Developer: aws login (temporary credentials)"] -->|"sts:AssumeRole"| TF["IAM role terraform-deployer"]
    TF -->|"state + native lock file"| S3["S3 state bucket (versioned)"]
    TF -->|"provisions"| VPC

    Client["Client (operator /32 only)"] -->|"HTTPS :443, HTTP :80"| NLB["Network Load Balancer (IP targets)"]

    subgraph VPC["VPC 10.10.0.0/16, us-east-2a + us-east-2b"]
        subgraph Public["Public subnets 10.10.0.0/20, 10.10.16.0/20"]
            NLB
            NAT["NAT gateway (1 in dev)"]
        end
        subgraph Private["Private subnets 10.10.32.0/20, 10.10.48.0/20: EKS managed nodes"]
            IGW["istio-gateway (Envoy)"]
            Edge["edge-gateway (Go :8080)"]
            Boot["cloud-boot-app (Java :8090)"]
            Audit["audit-service (Python :8000)"]
            ESO["External Secrets Operator"]
            LBC["AWS Load Balancer Controller"]
        end
    end

    NLB --> IGW
    IGW -->|"STRICT mTLS"| Edge
    Edge -->|"STRICT mTLS"| Boot
    Edge -->|"STRICT mTLS"| Audit
    Private -->|"egress"| NAT
    ESO -->|"IRSA"| SM["Secrets Manager (customer KMS key)"]
    LBC -->|"IRSA: creates and updates"| NLB
    Private -->|"image pull"| ECR["ECR (immutable tags, KMS)"]
    CP["EKS control plane 1.36"] -->|"audit, authenticator"| CW["CloudWatch Logs (7 days)"]
```

**Request path:** client, NLB, `istio-gateway` pod (the NLB targets pod IPs directly), `VirtualService edge-gateway`, `edge-gateway`, then `cloud-boot-app` and `audit-service`.

**Secret path:** Secrets Manager, ESO (using its IRSA role), Kubernetes `Secret`, pod environment.

---

## 3. Layer 1: Bootstrap & Identity (`workspaces/aws-bootstrap`)
Run once with the signed-in project identity. State is a **local file**; keep it.

| Resource | Purpose | Configuration |
| :--- | :--- | :--- |
| `aws_budgets_budget.monthly` | Spend guardrail, created first | `$50` monthly cost budget; email at 25%, 50%, 100% actual and 80% forecast; **credits and refunds excluded**, so spend is visible while credits pay |
| `aws_s3_bucket.tfstate` | Remote state | `three-service-mesh-tfstate-<account>`; versioned, SSE-S3, public access blocked, non-TLS requests denied, old versions expire after 30 days (keeping 5) |
| `aws_iam_role.deployer` | Everything Terraform does | Trusts only the developer role |
| `PowerUserAccess` attachment | Service permissions | All services except IAM and Organizations |
| `scoped-iam` inline policy | IAM needed for EKS | Read IAM; create and manage only `three-service-mesh-*` roles, policies, instance profiles and EKS OIDC providers (GKE too with `enable_cross_cloud`); explicit deny on modifying itself or the account settings below |
| `account_security.tf` | Settings an account has one of | CloudTrail, GuardDuty and the S3 account block, all off by default; see [cross_cloud.md](cross_cloud.md#related-hardening) |

### 3.1 Credential chain on the workstation
```text
aws login  ->  profile mci-login (login_session)
           ->  profile mci           (credential_process = aws configure export-credentials)
           ->  profile mci-deployer  (role_arn = terraform-deployer, source_profile = mci)
```
The `credential_process` bridge exists because `modules/aws` pins the AWS provider to `~> 5.0`, which predates native `aws login` support. Sessions last up to 12 hours.

### 3.2 Future: CI without stored keys (design only, **not implemented or tested**)
- **GitHub Actions:** an IAM OIDC provider for `token.actions.githubusercontent.com`; **two** roles. A read-only *plan* role trusted for `repo:<org>/<repo>:pull_request`, and an *apply* role trusted for `repo:<org>/<repo>:environment:<name>` or the main branch. Match with `StringEquals` on both `sub` and `aud`. A `sub` limited to `refs/heads/main` alone would break plan jobs on pull requests.
- **Terraform Cloud / Enterprise:** dynamic provider credentials (`TFC_AWS_PROVIDER_AUTH=true`, `TFC_AWS_RUN_ROLE_ARN`), with trust conditions on organization, project, workspace and run phase.
- **Check first:** whether the project's `sts` resource control policy allows federation from outside the organization.

---

## 4. Layer 2: Cloud Foundation (`workspaces/aws`, `compositions/aws`, `modules/aws`)

### 4.1 Environment profiles
| Setting (`envs/<env>.tfvars`) | `dev` | `staging` |
| :--- | :--- | :--- |
| `vpc_cidr` | `10.10.0.0/16` | `10.20.0.0/16` |
| `cluster_size` | `small` (min 2, max 3) | `medium` (min 3, max 4) |
| Node type | `m7i-flex.large` | `m7i-flex.large` |
| `single_nat_gateway` | `true` | `false` |
| `enable_ssm_bastion` | `false` | `false` |
| `log_retention_days` | 7 | 14 |
| State key | `platform/dev/terraform.tfstate` | `platform/staging/terraform.tfstate` |

`large` (`m6i.xlarge`) exists in code but needs a paid plan.

### 4.2 Networking (`modules/aws/vpc.tf`)
- VPC with DNS support, two public and two private subnets across two AZs. The default security group is emptied.
- Public subnets tagged `kubernetes.io/role/elb`; private tagged `kubernetes.io/role/internal-elb`.
- NAT: one gateway shared by both private route tables in dev (an `us-east` AZ failure there removes all egress); one per AZ in staging.
- Passing `private_subnet_ids` reuses an existing VPC.

#### Control plane access matrix
| Mode | Settings | Reachability |
| :--- | :--- | :--- |
| **Dev and staging (current)** | public + private endpoint, `eks_endpoint_public_cidrs` = operator `/32` | `kubectl` from the operator IP only. `0.0.0.0/0` is rejected by validation; an empty list is rejected by a precondition |
| **Private (coded, not tested)** | `eks_endpoint_public_access=false`, `enable_ssm_bastion=true` | `t4g.micro` SSM bastion with no inbound rules |

### 4.3 EKS cluster, nodes and add-ons (`main.tf`, `node_groups.tf`, `access.tf`)
- **Cluster:** Kubernetes `1.36`, secrets encrypted with a customer KMS key (`alias/three-service-mesh-<env>-eks-key`, rotation on), `authentication_mode = API_AND_CONFIG_MAP`.
- **Access (`access.tf`):** an explicit access entry plus `AmazonEKSClusterAdminPolicy` for whichever role applies Terraform. Declaring `access_config` without this left the creator with **no access** on first deployment.
- **Control plane logs:** `audit`, `authenticator` into a Terraform-owned log group with retention (otherwise EKS creates one that never expires).
- **Nodes:** managed node group, Amazon Linux 2023, `ON_DEMAND` (`SPOT` optional, untested), IMDSv2 required with hop limit 1, 30 GiB encrypted `gp3`. Each `m7i-flex.large` allows 29 pods.
- **Add-ons (observed versions):**

| Add-on | Version | Note |
| :--- | :--- | :--- |
| `vpc-cni` | `v1.22.4-eksbuild.14` | Pod IPs from the VPC |
| `kube-proxy` | `v1.36.0-eksbuild.65` | |
| `coredns` | `v1.14.7-eksbuild.35` | Waits for nodes |
| `aws-ebs-csi-driver` | `v1.68.1-eksbuild.1` | IRSA role; works with hop limit 1 |
| `metrics-server` | `v0.9.1-eksbuild.2` | Without it Istio's autoscalers report `Degraded` |

### 4.4 Registry, secrets and workload identity (`ecr.tf`, `secrets.tf`, `irsa_roles.tf`)
- **ECR:** one repository per service under `three-service-mesh-<env>/`; immutable tags, scan on push, KMS, keep last 10, `force_delete` outside prod so destroy is not blocked.
- **Secrets Manager:** `three-service-mesh/<env>/<service>`, created empty. Values are written by CLI, so they never enter Terraform state. No recovery window outside prod, so names can be reused immediately.
- **IRSA:** each role trusts one service account through the cluster OIDC provider.

| Service account | Role suffix | Permissions | Installed here |
| :--- | :--- | :--- | :--- |
| `external-secrets/external-secrets` | `external-secrets-irsa` | Read `three-service-mesh/<env>/*`, KMS | Yes |
| `kube-system/aws-load-balancer-controller` | `aws-lb-controller-irsa` | Upstream policy v3.7.0 (`policies/`) | Yes |
| `kube-system/ebs-csi-controller-sa` | `ebs-csi-role` | `AmazonEBSCSIDriverPolicy` | Yes |
| cert-manager, Crossplane, OpenBao, external-dns, cluster-autoscaler | various | Created by the module | **No**: unused roles, candidates for removal |

**IRSA, not EKS Pod Identity:** the code and `ClusterSecretStore` (`auth.jwt.serviceAccountRef`) are written for IRSA. Pod Identity is a possible later migration.

---

## 5. Layer 3: Platform, Service Mesh & Secrets (`gitops-platform/`)

Values are layered: `values.yaml`, `values-aws.yaml`, (`values-aws-staging.yaml`), then cluster-specific values printed by `bin/render_platform_values.sh` (VPC ID, role ARNs, allowed CIDR). Those are never committed.

### 5.1 Components and sync waves
| Wave | Component | Version | AWS specifics |
| :--- | :--- | :--- | :--- |
| `-50` | `istio-base` | `1.30.8` | CRDs |
| `-48` | `aws-load-balancer-controller` | `3.7.0` | `region` and `vpcId` set explicitly (hop limit 1 blocks discovery) |
| `-45` | `istio-cni` | `1.30.8` | `/opt/cni/bin`, `/etc/cni/net.d`, chained after VPC CNI |
| `-40` | `istiod` | `1.30.8` | JSON access logs, `holdApplicationUntilProxyStarts` |
| `-30` | `istio-gateway` | `1.30.8` | NLB: `external`, `ip` targets, `internet-facing`, `loadBalancerSourceRanges`; publishes only 80 and 443 |
| `-35` | `crossplane` | `2.3.1` | Packages and RBAC in `crossplane/setup/` |
| `-26` | `gatekeeper` | `3.18.2` | Non-root policy enforced (`deny`) |
| `-25` | `external-secrets` | `2.5.0` | IRSA annotation |
| `-24` | `aws-for-fluent-bit` | chart `0.2.1` | IRSA; ships container and kernel logs |
| `-20` | `openbao` | `0.28.3` | KMS auto-unseal, IRSA, `gp3` volume |
| `-16` | `prometheus` | chart `31.0.0` | Receives metrics from Alloy; 24h, in memory |
| `-15` | `jaeger` | chart `4.13.1` (Jaeger `2.20`) | Traces, in memory |
| `-14` | `alloy` | chart `1.16.0` | Scrapes mesh metrics, forwards traces |
| `-12` | `grafana` | chart `14.6.1` | Istio dashboards |
| `0` | `kiali` | `2.35.0` | Wired to Prometheus, Jaeger and Grafana |

ArgoCD itself: chart `argo-cd-10.20.0` (`v3.6.3`), `ClusterIP`.

> [!IMPORTANT]
> **Waves do not order these.** The Applications are applied directly with `helm template | kubectl apply`, not by a parent Application, so all sync at once. The guide waits for each deployment, and restarts the gateway pod if it started before `istiod` (it fails with `ImagePullBackOff` on `image: auto`).

### 5.2 Zero-trust mesh & secrets
- Namespace `cloud-boot-app` labelled `istio-injection: enabled`; sidecars run as native sidecars (init containers).
- `PeerAuthentication default-strict-mtls` (`STRICT`) and `AuthorizationPolicy default-deny-all`, with explicit allows using `cluster.local` identities:
  - `istio-gateway` to `edge-gateway` (`/api/overview`, `/api/events`, `/healthz`)
  - `edge-gateway` to `cloud-boot-app` (`/cloud-boot-app/*`)
  - `edge-gateway` and `cloud-boot-app` to `audit-service`
  - monitoring namespaces to `/metrics`
- **TLS:** the AWS overlays add an HTTPS server (TLS 1.2 minimum). `bin/seed_gateway_cert.sh` stores a **self-signed**, 30-day certificate in `three-service-mesh/<env>/gateway-tls`; ESO writes it to `istio-system/gateway-tls`. Port 80 stays open to the operator IP.
- **Health:** `cloud-boot-app` serves `/cloud-boot-app/actuator/health` without credentials (status only); the mesh policy still limits who can reach it. The gateway and verifier treat any non-2xx as unhealthy.
- `VirtualService` gives `POST /api/events` no retries and `GET` routes two.
- Each `ExternalSecret` binds `ClusterSecretStore/aws-secrets-manager`.

**Verified live:**

| Test | Result |
| :--- | :--- |
| Plaintext pod in `default` calls `audit-service` | Connection reset |
| In-mesh pod with an unlisted identity calls `audit-service` | `403 RBAC: access denied` |
| All three `ExternalSecret`s | `SecretSynced` |

### 5.2.1 Rate limiting and egress control (shared base)
| Control | Setting | Verified on `dev` |
| :--- | :--- | :--- |
| Local rate limit (`EnvoyFilter`) | `edge-gateway` inbound, 100 requests per 60s **per pod, shared by all clients and paths including health** | Burst of 250: 191 got `429` |
| Mesh egress | `outboundTrafficPolicy: REGISTRY_ONLY` plus a `Sidecar` limited to the namespace and `istio-system` | `example.com` blocked (TLS reset / `502`) |
| `ServiceEntry` | Allows `secretmanager.googleapis.com` | Reachable. **A Google host in the shared base**; the apps do not call a secret API (ESO does, outside the mesh) |

Egress control is applied by the sidecar proxy.

### 5.2.2 OpenBao
- One Raft replica in `dev`, three in `staging`; 10 GiB encrypted `gp3`.
- Seal: `awskms` with a dedicated rotating key (`alias/three-service-mesh-<env>-openbao-key`). Verified: unsealed by itself after the pod was deleted.
- `bin/init_openbao.sh` writes recovery keys and the root token to `three-service-mesh-ops/<env>/openbao-init`. The `-ops` prefix is outside what ESO can read.
- Installed for parity; the services still read Secrets Manager.

### 5.2.3 Crossplane
- `function-patch-and-transform` `v0.11.3`, `provider-kubernetes` `v1.4.1`, XRD `XThreeServiceMesh`.
- Verified: claim `three-service-mesh-aws-profile` is `SYNCED` and `READY` (ConfigMap-only composition).
- `composition-aws.yaml` is installed but **not claimed**: it creates an ArgoCD application that syncs the overlay from Git with pruning, and Git has an account placeholder.
- The XRD uses the deprecated `v1` API.

### 5.2.0 Database and secret values
- Every environment has a private RDS PostgreSQL 17 instance (`modules/aws/database.tf`), encrypted, with backups, and refusing connections without TLS. `database` in tfvars sets its size; `prod` adds a standby in a second zone and a final snapshot.
- Only `local` runs PostgreSQL as a pod (`components/postgres`).
- The app encrypts its connection but does not check the server's certificate.
- The RDS security group admits the EKS nodes; in the cluster, NetworkPolicy lets only `cloud-boot-app` pods out to port 5432. Liquibase in the app owns the schema.
- The password is generated by `bin/generate_secrets.py` and given to RDS by `bin/set_database_password.py`. It is never in Terraform state.
- `staging` and `prod` have deletion protection: set `database.deletion_protection = false` and apply before a destroy.
- **Not yet run on a cluster.**

### 5.2.4 Mesh observability
**Built and checked offline; not yet run on a cluster.**
```mermaid
flowchart LR
  mesh["sidecars, gateway, istiod"] -- "metrics (scraped)" --> alloy
  mesh -- "traces (OTLP)" --> alloy
  alloy --> prometheus
  alloy --> jaeger
  prometheus --> kiali
  jaeger --> kiali
  prometheus --> grafana
  jaeger --> grafana
```
- All UIs are `ClusterIP`; reach them by port-forward.
- Metrics and traces are held in memory and lost on restart.
- Every request is traced (`addons/mesh-telemetry.yaml`); lower the sampling before load testing.
- `edge-gateway` forwards trace headers, so its downstream calls join one trace.
- The sidecar egress scope allows the `monitoring` namespace so spans can leave `cloud-boot-app`.
- Jaeger stays at `2.20`: `2.21` removed query routes that Grafana's Jaeger data source uses.
- The GCP profiles leave this stack off; it assumes self-hosted Istio.

### 5.2.5 Admission policy
`K8sRequiredNonRoot` rejects Deployments, StatefulSets and DaemonSets in `cloud-boot-app` whose containers or init containers do not run as non-root. Bare Pods and Jobs are not covered. The earlier version looked for containers in the wrong field and could not flag a Deployment.

### 5.3 What differs from GKE and local k3s
| Topic | EKS | GKE Autopilot | Local k3s |
| :--- | :--- | :--- | :--- |
| Mesh control plane | Self-hosted `istiod` + `istio-cni` | Managed Cloud Service Mesh | Self-hosted |
| Mesh trust domain | `cluster.local` | `<project>.svc.id.goog` | `cluster.local` |
| Node access | Managed nodes, `istio-cni` allowed | `istio-cni` blocked | Full |
| Load balancer | NLB from a controller you install | Built in | k3s service LB |
| Pod identity | IRSA | Workload Identity | Static |
| Secret store | Secrets Manager | Secret Manager | OpenBao |
| Autoscaler metrics | Add `metrics-server` | Built in | Built in |

**EKS Auto Mode** was not chosen: it adds a per-instance fee and takes instance selection away from the Free-plan limits. `istio-cni` is not the reason.

### 5.4 Parity with GCP dev
| Capability | GCP dev | AWS dev |
| :--- | :--- | :--- |
| Crossplane, OpenBao, Gatekeeper | Installed | **Installed** |
| Alloy, Prometheus, Jaeger, Grafana, Kiali | Off | Configured, not yet run |
| Mesh, mTLS, authorization, secrets sync | Yes | **Yes** |
| Rate limit, egress control | `EnvoyFilter` may be ignored by managed mesh | **Both verified** |
| Log filtering, log metrics, alert, dashboard | `telemetry.tf` | **Built and verified** |
| VPC flow logs | Yes | **Built** |
| Image admission (Binary Authorization) | Yes | **Not built** |

With the earlier addon set: 44 pods, node memory 23 to 28%. Two nodes are enough; an earlier estimate that they would not fit was wrong.

---

## 6. Layer 4: Workloads, Sizing and High Availability
- **Services:** non-root, read-only root filesystem, `seccompProfile: RuntimeDefault`, all capabilities dropped, service account tokens not mounted.
- **Delivery:** the workload overlay is applied with `kubectl kustomize | sed | kubectl apply`, because the account ID in image URLs is a placeholder in Git. **ArgoCD does not reconcile the three services on AWS**, so drift in them is not corrected.
- **Sizes** (`fleet/apps/components/sizes/`): `small` 1 replica; `medium` 2 + `PodDisruptionBudget`; `large` 3 + budget + autoscaler.

| | `dev` (deployed) | `staging` (not deployed) |
| :--- | :--- | :--- |
| Service replicas | 1 | 2, zone spread, budgets |
| `istiod`, gateway, ESO, webhook, controller | 1 | 2 |
| NLB cross-zone | off | on |
| NAT | 1 | per AZ |

**Staging HA would cover:** loss of one node; loss of one AZ for egress and stateless services.
**It would not cover:** zone spread is `ScheduleAnyway` (a preference); ArgoCD is single-replica; the staging database has no standby; no node autoscaler; one Region.

---

## 7. Layer 5: Observability, Architecture Graph & Cost

### 7.1 Telemetry (`modules/aws/telemetry.tf` + `aws-for-fluent-bit`)
```mermaid
flowchart LR
    Pods["container logs"] --> FB["Fluent Bit (drops probe lines)"]
    Kernel["host kernel journal"] --> FB
    FB --> LG["log group .../application"]
    LG --> MF["3 metric filters"] --> AL["3 alarms"] --> SNS["SNS topic"] --> Mail["email subscriber"]
    LG --> DB["dashboard mesh-overview"]
    VPC["VPC flow logs"] --> FLG["log group /aws/vpc/.../flow"]
```

| GCP (`telemetry.tf`) | AWS | Verified on `dev` |
| :--- | :--- | :--- |
| Log exclusion for probes | Fluent Bit `grep` filter before ingestion | No log line contains a probe path |
| `istio_5xx_errors` | Metric filter on Envoy JSON `response_code >= 500` | 45 counted; alarm fired and cleared |
| `eso_sync_failures` | `external-secrets` records with `level = error` | 6 counted; alarm fired and cleared |
| `k8s_oom_events` | Kernel `oom-kill:` journal records | 1 counted; alarm fired and cleared |
| 5xx alert policy | Alarm above 5 per minute; OOM and sync alarms above 0 (extra) | Yes |
| Dashboard | `three-service-mesh-<env>-mesh-overview`: three signals, node CPU, recent 5xx | Created; not visually reviewed |
| VPC flow logs | `REJECT` in dev, `ALL` in staging, 10 minute windows | Streams present |
| Budget | Bootstrap budget: $50, alerts 25/50/100% and 80% forecast | Live |

- **Email:** the SNS topic has no subscriber until one is added (guide 6.11); AWS then requires confirmation.
- **Kernel input:** needs `Path /var/log/journal`; the container has no `machine-id`, and without the path it silently reads nothing.
- **Not covered:** node and pod memory graphs (needs Container Insights, which bills extra, or kube-state-metrics and node exporter, which are off). Mesh metrics and traces are section 5.2.4.
- **Control plane logs dominate volume:** about 66 MB per 30 minutes (mostly audit, with all addons) against 4 MB of application logs.

### 7.2 AWS inventory & full-stack topology (`aws_catalog.py`)
AWS has no free single call that returns resources with relationships (AWS Config bills per item), so `skill-code-map/scripts/aws_catalog.py` walks read-only `describe-*` and `list-*` APIs. It merges three layers: repository graph, live Kubernetes (`k8s_graphify_extract.py`) and AWS.

**Cross-layer bridges**

| Edge | Joined on |
| :--- | :--- |
| ServiceAccount `irsa-bound` IAM role | Trust policy subject |
| Load balancer and target group `routes-to-k8s-service` Service | Controller tags |
| Kubernetes Node `runs-on-instance` EC2 | Private DNS name |
| `ExternalSecret` `reads-remote-secret` Secrets Manager | Remote key = secret name |
| Kubernetes Secret `synced-by` `ExternalSecret` | Target name |
| Deployment `pulls-image-from` ECR | Exact registry and repository |
| IAM role `has-cluster-access` EKS cluster | Access entries |
| IAM policy or role `grants-access-to` KMS key, secret, log group, repository | Allow statements in policy documents |
| Istio `Gateway` `references-secret` TLS Secret | `credentialName`, in the gateway workload's namespace |
| Alarm `watches` metric filter `reads-from` log group; alarm `notifies` SNS topic | Metric name; action ARN (subscriber addresses are never stored) |
| Flow log `records` VPC and `writes-to` log group | Flow log settings |

**Verified on `dev` (2026-11-27, with all addons and telemetry):** 2,864 nodes and 1,429 links; 83 AWS nodes and 123 links touching them; no failed calls; no AWS link with a missing endpoint. Four Crossplane `composes-type` links point at a type name with no node (extractor behaviour). Mutating webhook configurations are left out because the secret scanner flags their CA bundles. VPC, subnet, security group, instance, volume, load balancer, target group, add-on, EIP and OIDC provider counts matched the AWS CLI. None of the seeded secret values appear in the files.

**Example: what depends on one secret** (`semantic_query.py impact`):
```mermaid
flowchart LR
    SM["secret three-service-mesh/dev/edge-gateway"] --- ES["ExternalSecret"] --- KS["K8s Secret"] --- D["Deployment edge-gateway"] --- SVC["Service"] --- VS["VirtualService"]
```

**Not covered:** KMS key policies, S3 bucket policies, policy conditions and `NotResource`, grants made with a bare `*` resource, dashboard contents, budgets, ENIs, launch templates, route tables and listeners as nodes, Route 53, other Regions.

> [!WARNING]
> "No dependents found" means **unknown**, not safe to delete. A `grants-access-to` link shows what a policy allows, not that it is used.

**Repository layer:** `graph_builder.py` links files only to the variables, modules and resources they reference, and skips downloaded modules under `.terraform/`.

### 7.3 Observed topology
| Item | Observed |
| :--- | :--- |
| Nodes | 2 x `m7i-flex.large`, one per AZ, `v1.36.5-eks`; 3 to 6% CPU and 23 to 28% memory idle with all addons |
| Pods | 44 of 58 slots with all addons |
| NLB listeners | `80`, `443` |
| NLB security group | Both ports from the operator `/32` only |
| Security groups open to `0.0.0.0/0` inbound | None |
| KMS aliases | platform key, `aws/ebs` |
| Not owned by Terraform | NLB, 3 target groups, controller security groups, node instances and volumes |

### 7.4 Cost
Estimates from list prices, **not measured**; excludes data transfer.

| Component | `dev` per hour | `staging` per hour | After destroy |
| :--- | :--- | :--- | :--- |
| EKS control plane | $0.10 | $0.10 | $0 |
| Nodes | ~$0.19 | ~$0.29 | $0 |
| NAT gateways | ~$0.045 | ~$0.09 | $0 |
| NLB and public IPv4 | ~$0.04 | ~$0.04 | $0 |
| RDS `db.t4g.micro` | not priced yet | not priced yet | $0 |
| **Total without RDS** | **~$0.37** | **~$0.52** | |

CloudWatch ingestion is extra: measured volume is roughly 3 GB a day of control plane logs and 0.2 GB of application logs, on the order of $1.50 to $2 a day at about $0.50 per GB (price not checked). Plus a few dollars a month for EBS, KMS keys, alarms, custom metrics and secrets while they exist. Bootstrap resources cost close to nothing.

---

## 8. Prerequisites, Verification & CI/CD
| Tool | Version used |
| :--- | :--- |
| AWS CLI | `2.34.30` (`>= 2.32` for `aws login`) |
| Terraform | `1.17.2` (`>= 1.11` required) |
| `kubectl`, `helm`, `podman` | recent |

| Check | Command | Covers |
| :--- | :--- | :--- |
| Terraform, mocked | `terraform test` in `modules/aws` and `workspaces/aws-bootstrap` | Free-plan limits, NAT count, access entry, budget settings |
| GitOps, offline | `python3 -m unittest tests/test_aws_gitops.py` | Values, overlays, teardown ordering and cluster guard |
| Live | `python3 bin/verify_deployment.py aws` | 19 checks including signed end-to-end requests |
| Graph tools | `tests/test_aws_catalog.py`, `tests/test_k8s_graphify_edges.py` (parent repository) | Edges, redaction, read-only calls |

**CI:** `.github/workflows/terraform.yml` has no AWS credentials and targets `main`; it does not validate this platform. `tests/test_consolidated_infra.py` has two failures that predate the AWS work.
