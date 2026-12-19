# Local k3s Cluster

How the local cluster is put together and how to rebuild or adopt it.

| Layer | Where | What |
|---|---|---|
| Host | `workspaces/local-platform/host/k3s/` | k3s flags and registry mirror |
| Platform | `workspaces/local-platform/` | ArgoCD, cert-manager, MetalLB, Crossplane, Postgres operator, Gitea, Kargo, VictoriaMetrics |
| Platform objects | `workspaces/local-platform/manifests/` | Address pool, CA issuer, image registry, Grafana database, and `argocd-apps.yaml` (applied separately after the mesh) |
| Mesh | `workspaces/local/` | Istio with its CNI plugin, External Secrets, OpenBao, the mesh Application |

The platform and the mesh have separate Terraform state, so destroying the mesh leaves Gitea and the databases alone. Platform releases also set `prevent_destroy`.

## Kargo values

Kargo's admin hash and signing key are not in git. Set them in the shell for every plan or apply (requires `jq` and `htpasswd`):

```bash
# From a running cluster
kargo_value() { helm get values kargo -n kargo -o json | jq -r ".api.adminAccount.$1"; }
export TF_VAR_kargo_admin_password_hash="$(kargo_value passwordHash)"
export TF_VAR_kargo_token_signing_key="$(kargo_value tokenSigningKey)"
```

On a new cluster, make them with `htpasswd -bnBC 10 "" '<password>' | tr -d ':\n'` and `openssl rand -base64 29`. Terraform state holds both in plain text; it is ignored by git, so keep it private.

## Adopt the running cluster

```bash
terraform -chdir=workspaces/local-platform init
terraform -chdir=workspaces/local-platform plan -var=adopt_existing=true -out=tfplan
terraform -chdir=workspaces/local-platform apply tfplan
```

The plan must say `0 to destroy`. Later plans do not need `adopt_existing`.

A live dry run shows no Secret changes; only the `prometheus-node-exporter` DaemonSet changes meaningfully (redundant `--path.procfs` and `--path.sysfs` flags are dropped because the chart already passes them). After applying `workspaces/local` with Istio CNI enabled, restart the `cloud-boot-app` workloads once (`kubectl rollout restart deployment -n cloud-boot-app`) so existing pods switch from `istio-init` to `istio-cni`.

## Build a new cluster

```bash
# 1. k3s v1.35.5+k3s1, then copy host files with mode 600
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=v1.35.5+k3s1 INSTALL_K3S_SKIP_START=true sh -
sudo mkdir -p /etc/systemd/system/k3s.service.d /etc/rancher/k3s
sudo cp workspaces/local-platform/host/k3s/10-flags.conf /etc/systemd/system/k3s.service.d/10-flags.conf
sudo cp workspaces/local-platform/host/k3s/registries.yaml /etc/rancher/k3s/registries.yaml
sudo chmod 600 /etc/systemd/system/k3s.service.d/10-flags.conf /etc/rancher/k3s/registries.yaml
# Replace <node-name> in 10-flags.conf first. On an existing cluster, use the name from `kubectl get nodes`.
# With ufw on, allow the pod and service ranges: 10.42.0.0/16 and 10.43.0.0/16
sudo systemctl daemon-reload && sudo systemctl start k3s

# Kubeconfig for kubectl (k3s writes /etc/rancher/k3s/k3s.yaml with mode 600)
mkdir -p ~/.kube
sudo cp /etc/rancher/k3s/k3s.yaml ~/.kube/config
sudo chown "$(id -u):$(id -g)" ~/.kube/config
chmod 600 ~/.kube/config

# 2. Export both TF_VAR_kargo_* variables before the first terraform command
#    (Terraform evaluates required variable validations even with -target)
export TF_VAR_kargo_admin_password_hash="$(htpasswd -bnBC 10 "" '<password>' | tr -d ':\n')"
export TF_VAR_kargo_token_signing_key="$(openssl rand -base64 29)"

# 3. Foundation, webhooks, CA seed, platform objects, DB login copy, then the rest
terraform -chdir=workspaces/local-platform init
terraform -chdir=workspaces/local-platform apply -target=helm_release.foundation
kubectl -n metallb-system rollout status deploy/metallb-controller
kubectl -n cert-manager rollout status deploy/cert-manager-webhook
kubectl -n postgres-operator rollout status deploy/postgres-operator
# bin/seed_local_platform.sh also waits for the Grafana DB login created by apply -k below,
# so run "ca" before apply -k and "copies" after.
bin/seed_local_platform.sh ca
kubectl apply -k workspaces/local-platform/manifests
bin/seed_local_platform.sh copies
terraform -chdir=workspaces/local-platform plan -out=tfplan
terraform -chdir=workspaces/local-platform apply tfplan

# 4. Mesh: continue with "Local (k3s) End-to-End" in the README

# 5. ArgoCD Applications (kept out of kustomization.yaml so cloud-boot-app is created
#    by workspaces/local with Istio injection and pod-security labels first)
kubectl apply -f workspaces/local-platform/manifests/argocd-apps.yaml
```

## Known limits

- **Both ArgoCD Applications in `argocd-apps.yaml` are `Degraded` on the live cluster today.** `cloud-boot-app-infra` is `OutOfSync/Degraded` because Crossplane providers and bindings are not codified here; `cloud-boot-app-workload` is `Synced/Degraded` on 0/2 replicas (missing `cloud-boot-app-workload` ServiceAccount).
- **`gitops-platform/values.yaml` still points ArgoCD at the old Istio bucket.** All four Istio charts reference `istio-release.storage.googleapis.com`, which started returning HTTP `403` to anonymous downloads in December 2026 (affects AWS and GCP deployments). Local uses `bin/fetch_istio_charts.sh` instead.
- **No NetworkPolicy enforcement.** See `host/k3s/10-flags.conf`.
- **The `traefik` ingresses do nothing.** Traefik is disabled, so the ArgoCD, Kargo and Grafana hostnames are not served. Use `kubectl port-forward` (ArgoCD sets `server.insecure: true`).
- **Grafana DB SSL uses `require`, not `verify-full`.** Set via `GF_DATABASE_SSL_MODE` in `values/victoria-metrics-k8s-stack.yaml`.
- **The image registry and OpenBao keep nothing.** A replaced pod loses its images or secrets.
- **Not covered:** data in volumes, the `root-infra-app` Application and the `vmkube-1` cluster Secret it uses, the `cloud-boot-db` database, Crossplane's `provider-helm`, and the cluster-admin bindings for its providers. The versions in `crossplane/setup/` are newer than the ones running.
