# GKE Security Foundations: High-Fidelity Manual

## Overview
GKE security is a defense-in-depth requirement. In a production environment, reliance on default configurations—such as default Compute Engine service accounts, public internet access for control planes, and unverified container images—presents unacceptable security risks. This manual outlines the mandatory security posture for GKE, integrating Workload Identity, Binary Authorization, and Pod Security Standards to create a production-hardened container platform.

## 1. Binary Authorization (BinAuth)
Binary Authorization provides critical software supply chain security. It ensures that only trusted container images (images signed by verified authorities/attestors) can be deployed to the cluster.

### Implementation Strategy
1. **Define Attestors**: Define authorities (attestors) in the BinAuth policy that must cryptographically sign images before they are eligible for deployment.
2. **Policy Enforcement**: Configure the cluster to use `PROJECT_SINGLETON_POLICY_ENFORCE`. This forces the GKE control plane to check the attestation for every pod deployment request.
3. **Attestation Workflow**: Use Cloud Build to sign images upon successful build, creating an attestation that the BinAuth webhook verifies.

### Terraform Best Practices
```hcl
resource "google_container_cluster" "primary" {
  binary_authorization {
    evaluation_mode = "PROJECT_SINGLETON_POLICY_ENFORCE"
  }
}
```

## 2. Workload Identity
Workload Identity is the Google Cloud-recommended method to provide Kubernetes service accounts (KSAs) with Google Service Account (GSA) permissions. This eliminates the need for long-lived service account keys, which are highly susceptible to exfiltration.

### Security Hardening: IAM Conditions
When binding GSAs to KSAs, leverage IAM conditions to limit the scope of the identity, ensuring that service account impersonation is restricted to a specific Kubernetes namespace and service account.

```hcl
resource "google_service_account_iam_member" "workload_identity_user" {
  service_account_id = google_service_account.k8s_sa.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.gcp_project_id}.svc.id.goog[${var.namespace}/${var.k8s_sa}]"
  
  condition {
    title       = "restrict_namespace"
    description = "Limit impersonation to specific K8s namespace"
    expression  = "resource.name == 'projects/-/serviceAccounts/${google_service_account.k8s_sa.email}'"
  }
}
```

## 3. Pod Security Admission (PSA)
GKE Autopilot clusters implicitly enforce Pod Security Standards. For manual node clusters, PSA must be explicitly managed via namespace labels to prevent pods from running as root, mounting host paths, or having unnecessary privileges.

### Enforcement Protocol
- **Restricted Profile**: Always enforce `pod-security.kubernetes.io/enforce=restricted` for all production workloads.
- **Auditing**: Always pair with `pod-security.kubernetes.io/audit=restricted` to identify potential violations in lower environments.

## 4. Troubleshooting Protocols
- **Workload Identity Failure**: If a pod logs `403 Access Denied` when calling GCP APIs, check the GSA email in the KSA annotation and verify the `roles/iam.workloadIdentityUser` binding in GCP IAM.
- **Image Denied**: If a pod deployment is rejected, verify the image digest and check if the image is signed by an Attestor in the BinAuth policy.
- **Network Connectivity**: Use `gcloud compute firewall-rules list` to debug VPC connectivity issues for GKE nodes.

## 5. Security Checklist
- [ ] Are all clusters using Workload Identity?
- [ ] Is Binary Authorization set to `PROJECT_SINGLETON_POLICY_ENFORCE`?
- [ ] Are IAM conditions enforced on sensitive bindings?
- [ ] Is public internet access disabled on Cloud Run?
- [ ] Are GKE node pools restricted by Pod Security Admission?
