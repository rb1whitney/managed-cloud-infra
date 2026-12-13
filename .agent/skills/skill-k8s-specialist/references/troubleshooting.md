# K8s Troubleshooting Guide

## 1. Node Pressure/Resource Exhaustion
- **Symptom**: Pods are evicted, nodes marked `MemoryPressure`.
- **Diagnose**: `kubectl top nodes` then `kubectl top pods -A --sort-by=memory`
- **Remediate**: Adjust resource requests for offending pods or scale node pool.

## 2. RBAC Forbidden
- **Symptom**: 403 Forbidden on API requests.
- **Diagnose**: `kubectl auth can-i <verb> <resource> --as=system:serviceaccount:<namespace>:<sa>`
- **Remediate**: Update Role/RoleBinding to include missing verb/resource.

## 3. Pod Security Admission Rejection
- **Symptom**: Pod fails to start, error regarding restricted PSA.
- **Diagnose**: `kubectl describe pod <pod> | grep -A 5 "Events:"`
- **Remediate**: Update `securityContext` (set `runAsNonRoot: true`, `allowPrivilegeEscalation: false`).
