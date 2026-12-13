# External Secrets Operator (ESO) & Container Build Hygiene

## 1. GitOps Bootstrap Ordering (`gitops-platform` -> Webhook -> `overlays/gcp`)
- **Symptom**: `kubectl apply -k gitops-platform/fleet/apps/overlays/gcp` fails with:
  - `no matches for kind "ClusterSecretStore" in version "external-secrets.io/v1"`, or
  - `no endpoints available for service "external-secrets-webhook"`.
- **Fix**:
  1. Install ArgoCD (`helm upgrade --install argocd argo/argo-cd ...`).
  2. Apply root `gitops-platform` Application CRs (`helm template gitops-platform ./gitops-platform | kubectl apply -f -`).
  3. Wait for ESO webhook readiness: `kubectl rollout status deployment/external-secrets-webhook -n external-secrets --timeout=180s`.
  4. Apply `kubectl apply -k gitops-platform/fleet/apps/overlays/gcp`.

## 2. `SecretSyncedError`: `secretmanager.versions.access` Denied
- **Cause A (Unseeded Secrets)**: `edge-gateway`, `cloud-boot-app`, and `audit-service` secrets do not exist in GCP Secret Manager yet.
- **Cause B (Missing KSA Annotation)**: `sa/external-secrets` in namespace `external-secrets` lacks `iam.gke.io/gcp-service-account: <project>-eso-wi@<project_id>.iam.gserviceaccount.com`.
- **Fix**:
  ```bash
  printf '{"EDGE_API_KEY":"%s"}' "$(openssl rand -hex 24)" | gcloud secrets create edge-gateway --data-file=- --project "$GCP_PROJECT_ID"
  printf '{"DATABASE_PASSWORD":"%s","APP_API_KEY":"%s"}' "$(openssl rand -hex 24)" "$(openssl rand -hex 24)" | gcloud secrets create cloud-boot-app --data-file=- --project "$GCP_PROJECT_ID"
  printf '{"AUDIT_SIGNING_KEY":"%s"}' "$(openssl rand -hex 24)" | gcloud secrets create audit-service --data-file=- --project "$GCP_PROJECT_ID"

  kubectl annotate sa external-secrets -n external-secrets \
    iam.gke.io/gcp-service-account="three-service-mesh-eso-wi@${GCP_PROJECT_ID}.iam.gserviceaccount.com" --overwrite
  kubectl rollout restart deployment/external-secrets -n external-secrets
  ```

## 3. `podman build` OOM (`cannot allocate memory`) on `COPY .`
- **Symptom**: `podman build` on `projects/cloud-boot-app` fails copying `.terraform/providers/.../terraform-provider-aws_*` (`unexpected EOF` / `cannot allocate memory`).
- **Fix**: Ensure `.dockerignore` excludes `.git`, `**/.terraform`, `*.tfstate*`, and `target/`.
