---
name: skill-gcp-specialist
description: High-fidelity GCP GKE and Workload Identity specialist.
---
# GCP Specialist: Production Engineering Toolkit

This skill provides the operational logic, security hardening, and troubleshooting protocols for GCP GKE Autopilot and IAM security.

## 1. Workload Identity Hardening
All GKE workloads MUST use Workload Identity. Never use default Compute Engine service accounts.

### Terraform: IAM Condition Enforcement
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

## Troubleshooting
Refer to: [Terraform Failure Analysis](references/terraform-failure-analysis.md)
Refer to: [Best Practices](references/best-practices.md)

### Failure Scenario: Workload Identity Permission Denied
- **Failure Code**: 403 Forbidden
- **Diagnostic Command**: `gcloud iam service-accounts get-iam-policy <sa-email>`
- **Step-by-Step Resolution**:
  1. Check if `workloadIdentityUser` binding exists for the KSA.
  2. Verify the namespace and KSA name match the binding condition.
  3. Re-apply the IAM binding with the corrected condition if namespace mismatch is detected.

### Failure Scenario: Cloud Run VPC Connector Failure
- **Failure Code**: ConnectorUnreachable
- **Diagnostic Command**: `gcloud run services describe <service> --platform managed --region <region>`
- **Step-by-Step Resolution**:
  1. Verify the VPC connector's subnet range is active.
  2. Check firewall rules for egress traffic from the connector's subnet.
  3. Re-create the VPC connector if the subnet is updated.

### Failure Scenario: Binary Authorization Denied
- **Failure Code**: ImagePolicyViolation
- **Diagnostic Command**: `gcloud container clusters describe <cluster> --zone <zone> --format="value(binaryAuthorization)"`
- **Step-by-Step Resolution**:
  1. Audit the pod logs for the denied image digest.
  2. Confirm the image is signed by a registered Attestor.
  3. Sign the image using the authorized keys if attestation is missing.

## 3. Operational Engagement Workflow
| Reference Document | Trigger Scenario |
| :--- | :--- |
| `references/gke-hardening.md` | GKE cluster security/Autopilot hardening audits. |
| `references/workload-identity-deep-dive.md` | Workload Identity permission denied/IAM issues. |
| `references/binary-authorization.md` | Attestor failure / ImagePolicyViolation. |
| `references/cloud-run-vpc-debug.md` | Cloud Run to GKE connectivity failures. |
| `references/terraform-failure-analysis.md` | Provisioning failures during `terraform plan` or `apply`. |
| `references/best-practices.md` | Advanced architectural design/hardening (Do/Don'ts). |
| `references/advanced-management.md` | Deep-dive operational infrastructure tasks. |

## 4. Operational CLI Protocols
### GKE Security Audit
```bash
# Check Binary Authorization status
gcloud container clusters list --format="json" | jq -r '.[] | .name + ":" + (.binaryAuthorization.enabled | tostring)'

# Verify Workload Identity
gcloud container clusters describe <cluster-name> --zone <zone> --format="value(name, workloadIdentityConfig.workloadPool)"
```

### Cloud Run Ingress Audit
```bash
# Verify no public ingress
gcloud run services describe <service-name> --platform managed --region <region> --format="value(status.url)"
```

## 5. Advanced Infrastructure Management
Refer to: [Advanced Management Reference](references/advanced-management.md)
