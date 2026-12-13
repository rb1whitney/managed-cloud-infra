---
name: skill-k8s-specialist
description: High-fidelity Kubernetes Pod Security and RBAC specialist.
---
# K8s Specialist: Production Engineering Toolkit

This skill provides the operational logic, security hardening, and troubleshooting protocols for Kubernetes clusters.

## Troubleshooting
Refer to: [Terraform Failure Analysis](references/terraform-failure-analysis.md)
Refer to: [Best Practices](references/best-practices.md)

### Failure Scenario: RBAC Forbidden
- **Failure Code**: 403 Forbidden
- **Diagnostic Command**: `kubectl auth can-i <verb> <resource> --as=system:serviceaccount:<namespace>:<sa>`
- **Step-by-Step Resolution**:
  1. Identify the missing verb or resource in the Role or ClusterRole.
  2. Update the Role or RoleBinding with the necessary permissions.
  3. Validate the permission change using `auth can-i` again.

### Failure Scenario: Pod Security Admission Rejection
- **Failure Code**: PSA-Restricted-Violation
- **Diagnostic Command**: `kubectl describe pod <pod> | grep -A 5 "Events:"`
- **Step-by-Step Resolution**:
  1. Identify which policy rule was violated (e.g., runAsNonRoot, allowPrivilegeEscalation).
  2. Modify the pod manifest's `securityContext`.
  3. Re-apply the manifest.

### Failure Scenario: Node Pressure
- **Failure Code**: NodePressure
- **Diagnostic Command**: `kubectl top nodes`
- **Step-by-Step Resolution**:
  1. Identify the nodes under resource pressure.
  2. Examine pod resource requests/limits on those nodes: `kubectl get pods --field-selector spec.nodeName=<node> -o yaml`
  3. Scale node pools or adjust application resource requests to match node capacity.

## 3. Operational Engagement Workflow
| Reference Document | Trigger Scenario |
| :--- | :--- |
| `references/pod-security.md` | PSA violations, pod startup failures. |
| `references/rbac-hardening.md` | RBAC forbidden/403 errors. |
| `references/network-policies.md` | Service-to-service communication failures. |
| `references/admission-controller-latency.md` | Webhook timeout/latency spikes. |
| `references/terraform-failure-analysis.md` | Provisioning failures during `terraform plan` or `apply`. |
| `references/best-practices.md` | Advanced architectural design/hardening (Do/Don'ts). |
| `references/advanced-management.md` | Deep-dive operational infrastructure tasks. |

## 4. Operational CLI Protocols
### Audit Cluster Roles
```bash
# Find roles with overly permissive access
kubectl get clusterroles -o json | jq '.items[] | select(.rules[].verbs[]=="*") | .metadata.name'
```

### Audit Privileged Pods
```bash
# Check for privileged containers
kubectl get pods --all-namespaces -o json | jq '.items[] | select(.spec.containers[].securityContext.privileged==true) | .metadata.name'
```

## 5. Advanced Cluster Management & Auditing
Refer to: [Advanced Management Reference](references/advanced-management.md)
