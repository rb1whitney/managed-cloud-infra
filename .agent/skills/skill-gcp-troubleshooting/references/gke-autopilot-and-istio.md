# GKE Autopilot & Istio Migration Caveats

## 1. `KUBECONFIG` Isolation & `gke-gcloud-auth-plugin`
- **Symptom**: `gcloud container clusters get-credentials` fails with `Unable to create private file [/etc/rancher/k3s/k3s.yaml]: Operation not permitted` or `gke-gcloud-auth-plugin was not found`.
- **Fix**:
  ```bash
  gcloud components install gke-gcloud-auth-plugin --quiet
  export KUBECONFIG="${HOME}/.kube/gke-dev.yaml"
  gcloud container clusters get-credentials three-service-mesh-dev-gke \
    --region us-central1 --project <GCP_PROJECT_ID>
  ```

## 2. GKE Autopilot Warden vs OSS `istio-cni`
- **Symptom 1 (`kube-system` blocked)**: `GKE Warden authz [denied by managed-namespaces-limitation]: namespace "kube-system" is managed and verb "patch" is denied`.
  - **Fix**: Deploy `istio-cni` into `istio-system`, never `kube-system`.
- **Symptom 2 (`NET_ADMIN` + writable `hostPath` blocked)**:
  - `admission webhook "warden-validating.common-webhooks.networking.gke.io" denied the request`
  - `[denied by autogke-default-linux-capabilities]: linux capability 'NET_ADMIN,SYS_ADMIN' on container 'install-cni' not allowed`
  - `[denied by autogke-no-write-mode-hostpath]: hostPath volume cni-bin-dir, cni-net-dir, cni-socket-dir, /proc disallowed in Autopilot`
- **Downstream Impact**: Without `istio-cni-node` running, injected application pods fail in `Init:Error` inside `istio-validation` (`dial tcp 127.0.0.1:0->127.0.0.6:15002: connect: connection refused`).
- **Architectural Options**:
  1. **GKE Autopilot + Managed Cloud Service Mesh (Recommended for Autopilot)**: Enable Google-managed Cloud Service Mesh (`google_gke_hub_feature.mesh` + `fleet_management = "MANAGEMENT_AUTOMATIC"`), which handles CNI and `istiod` in Google's control plane without user `hostPath`/`NET_ADMIN` DaemonSets.
  2. **GKE Standard (for OSS Istio Helm charts)**: Switch the node pool to GKE Standard (`e2-small`/`e2-medium`) if running upstream OSS `istio/cni` `1.30.8` unchanged.

## 3. `istio-gateway` `ImagePullBackOff` on `docker.io/library/auto:latest`
- **Symptom**: `istio-gateway` pod fails pulling `docker.io/library/auto:latest`.
- **Cause**: `istio/gateway` Helm chart sets `image: auto`, expecting `istiod`'s mutating webhook to rewrite it to `proxyv2`. If `istio-gateway` is created while `istiod` is still `Pending`, the pod retains `auto`.
- **Fix**: Once `istiod` is `1/1 Running`, delete the gateway pod:
  ```bash
  kubectl delete pod -n istio-system -l istio=gateway
  ```
