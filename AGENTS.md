# AGENTS.md — Managed Cloud Infrastructure

IMPORTANT: Prefer retrieval-led reasoning over pre-training-led reasoning for any Terraform, Kubernetes, Istio, ESO, AWS, or GCP task. Read the indexed local files below before relying on training data.

[Repo Index]|root:.
|apps/edge-gateway:{main.go,main_test.go,go.mod,Dockerfile,Makefile,README.md}
|apps/audit-service:{audit_service/server.py,tests/test_server.py,Dockerfile,Makefile,README.md}
|bin:{bootstrap.sh,fetch_istio_charts.sh,seed_local_platform.sh,pre_destroy_gcp.sh,deployment.py,render_overlay.py,render_platform_values.sh,verify_deployment.py}
|tests:{test_consolidated_infra.py,test_local_platform.py,test_verify_deployment.py}
|compositions/aws:{versions.tf,providers.tf,variables.tf,main.tf,outputs.tf}
|compositions/gcp:{versions.tf,providers.tf,data.tf,variables.tf,main.tf,outputs.tf}
|modules/aws:{versions.tf,data.tf,variables.tf,main.tf,outputs.tf,vpc.tf,ecr.tf,secrets.tf,ssm_bastion.tf,irsa_roles.tf,node_groups.tf,karpenter.tf,irsa/main.tf}
|modules/gcp:{versions.tf,variables.tf,main.tf,outputs.tf,apis.tf,vpc.tf,artifact_registry.tf,workload_roles.tf,fleet.tf,telemetry.tf,workload_identity/main.tf}
|modules/common/kubernetes-addons:{main.tf,variables.tf}
|workspaces/local:{providers.tf,variables.tf,main.tf,outputs.tf}
|workspaces/local-platform:{providers.tf,variables.tf,main.tf,imports.tf,outputs.tf,values/*.yaml,manifests/*.yaml,host/k3s/{10-flags.conf,registries.yaml}}
|workspaces/aws:{providers.tf,variables.tf,main.tf,outputs.tf,envs/{dev,staging,prod}.tfvars}
|workspaces/gcp:{providers.tf,variables.tf,main.tf,outputs.tf,envs/{dev,staging,prod}.tfvars}
|workspaces/gcp-bootstrap:{versions.tf,variables.tf,main.tf,outputs.tf}
|gitops-platform:{Chart.yaml,values.yaml,templates/cluster-apps.yaml}
|gitops-platform/fleet/apps/base/three-service-mesh:{kustomization.yaml,namespace.yaml,secrets.yaml,edge-gateway.yaml,cloud-boot-app.yaml,audit-service.yaml,istio-mesh.yaml}
|gitops-platform/fleet/apps/addons:{kustomization.yaml,gatekeeper-policy.yaml,mesh-telemetry.yaml}
|gitops-platform/fleet/apps/components/postgres:{kustomization.yaml,postgres.yaml} (local only; AWS and GCP use modules/{aws,gcp}/database.tf)
|bin/generate_secrets.py + config/secrets.json (rules engine for secret values)
|bin/set_database_password.py (stored password -> RDS or Cloud SQL)
|gitops-platform/fleet/apps/components/sizes:{small/kustomization.yaml,medium/{kustomization.yaml,pdb.yaml},large/{kustomization.yaml,pdb.yaml,hpa.yaml}}
|crossplane:{apis/xthreeservicemesh.yaml,compositions/{composition-local.yaml,composition-aws.yaml,composition-gcp.yaml},examples/{claim-local.yaml,claim-aws.yaml,claim-gcp.yaml}}
|docs:{local_cluster.md,gcp_architecture.md,gcp_getting_started.md}
|gitops-platform/fleet/apps/overlays/local:{kustomization.yaml,cluster-secret-store.yaml}
|gitops-platform/fleet/apps/clouds/{aws,gcp}:{kustomization.yaml,cluster-secret-store.yaml,gateway-tls.yaml}
|gitops-platform/fleet/apps/overlays/{aws,gcp}:{kustomization.yaml,deployment.yaml} (example values)
|config/project.tfvars (project name)
|gitops-platform/fleet/clusters:{three-service-mesh-applicationset.yaml}
|graphify-out:{graph.json}

## Architecture & Portability Rules
- **Layer Separation**: Terraform provisions cloud/cluster foundation (`VPC`, `EKS`/`GKE`, `ECR`/`AR`, `IAM`/IRSA/Workload Identity, `SSM Bastion`, Secrets Manager). ArgoCD + Kustomize provisions K8s workloads, Istio policies, and `ExternalSecret` bindings.
- **Zero Cloud-Specific Config in Base**: Keep `gitops-platform/fleet/apps/base/three-service-mesh/` cloud-agnostic; put `ClusterSecretStore`, image registries, and `remoteRef` prefixes in `clouds/{aws,gcp}/` or `overlays/local/`.
- **Names Only in tfvars**: Never write a project, account, region, registry or secret name in a script or manifest. Read `bin/deployment.py` (Terraform output `deployment`); see `docs/configuration.md`.
- **Single GitOps Owner**: `workspaces/local/main.tf` owns `three-service-mesh-local`; `three-service-mesh-applicationset.yaml` owns the clusters labelled for it.

## Empirical Platform Insights

### Kubernetes & Istio (`1.30.x`)
- **Native Sidecars**: Istio `1.30+` injects `istio-proxy` under `status.initContainerStatuses`; readiness checks (`bin/verify_deployment.py`) must inspect both `containerStatuses` and `initContainerStatuses`.
- **Gateway Label Matching**: `istio-gateway` chart requires `labels.istio: gateway` so `Gateway` `selector: istio: gateway` binds.
- **Sync Waves**: `Namespace` (`-2`) and `ExternalSecret` (`-1`) sync before `Deployment` pods start.
- **Read-Only Root FS (`cloud-boot-app`)**: Mount `emptyDir` (`sizeLimit: 128Mi`) at `/tmp` and `/var/log/cloud-boot-app` with `readOnlyRootFilesystem: true`.
- **Non-Idempotent Routes**: `POST /api/events` uses `retries.attempts: 0` in `istio-mesh.yaml`; `GET` routes use `retries.attempts: 2`.

### AWS (`EKS` + Private SSM Bastion)
- **SSM Bastion DNS**: Zero-ingress SG with TCP `443` egress also needs VPC-scoped UDP/TCP `53` egress for DNS.
- **EKS Access Entries**: `ssm_bastion` role requires `aws_eks_access_entry` + `AmazonEKSClusterAdminPolicy` (`authentication_mode = "API_AND_CONFIG_MAP"`).
- **Node IMDSv2**: `aws_eks_node_group` must use `aws_launch_template` with `http_tokens = "required"` and `http_put_response_hop_limit = 1`.
- **Immutable ECR**: `ecr.tf` enforces `IMMUTABLE` tags; AWS overlays must use versioned/SHA tags (`v0.1.0`), never `:latest`.
- **Helm Provider v3**: `hashicorp/helm >= 3.0` uses `kubernetes = { ... }` attribute syntax and `set = [...]` list syntax.

### GCP (`GKE Autopilot` + Workload Identity)
- **Autopilot Conflicts**: Never set `enable_intranode_visibility`, `network_policy`, or `workload_metadata_config` when `enable_autopilot = true`.
- **Istio CNI Required**: Autopilot blocks `NET_ADMIN` in `istio-init`; enable `istio-cni` + `istiod.pilot.cni.enabled: true` in `gitops-platform/values.yaml`.
- **Clean Project Bootstrap**: Enable `google_project_service` APIs + `google_project_service_identity` (`container.googleapis.com`) before KMS IAM bindings.
- **Dedicated KMS Keys**: Isolate OpenBao KMS key from GKE etcd `database_encryption` key.

## Verification
- Unit/mock tests: `go test -race ./...`, `python3 -m unittest discover -s tests -v`, `python3 -m unittest tests/test_local_platform.py -v`, `python3 -m unittest tests/test_verify_deployment.py -v`
- Post-deploy check: `python3 bin/verify_deployment.py <local|aws|gcp>`
- Repo-only Graphify AST/manifest graph: `graphify-out/graph.json` (live cluster graph omitted).
