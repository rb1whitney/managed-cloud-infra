# Pod Security Standards (PSS) & RBAC Hardening Guide

## Overview
Securing a Kubernetes cluster requires an aggressive defense-in-depth strategy. Relying on default settings is equivalent to running an unhardened environment. This guide outlines the mandatory enforcement of Pod Security Standards (PSS) through Pod Security Admission (PSA) and the implementation of least-privilege Role-Based Access Control (RBAC).

## 1. Pod Security Standards (PSS)
Kubernetes Pod Security Standards provide a structured mechanism for enforcing security posture across the entire cluster.

### Enforcement Profiles
- **Privileged**: Unrestricted policy, providing the widest possible level of permissions. This should **never** be used for production workloads.
- **Baseline**: Minimally restrictive policy, intended to prevent known privilege escalation attacks while still allowing most common application patterns.
- **Restricted**: Highly restrictive policy, following all current Pod Hardening best practices. This **must** be the default for all production workloads.

### Implementation Strategy
Use Pod Security Admission (PSA) to enforce these profiles at the namespace level via labeling:
```bash
# Enforce restricted profile for a namespace
kubectl label namespace <namespace> pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/enforce-version=latest \
  pod-security.kubernetes.io/audit=restricted
```
*Note: Always use `enforce` for production and `audit` for detecting policy violations before enforcing them in newer environments.*

## 2. RBAC Least-Privilege Hardening
RBAC is often misconfigured, granting broad cluster-level permissions to service accounts that only require namespace-level read access.

### Core Principles
1. **Never use `cluster-admin` for applications**: Scoped permissions are mandatory.
2. **Use Role and RoleBinding**: Grant permissions within a specific namespace, not across the entire cluster.
3. **Regular Audit**: Use `kubectl auth can-i` frequently to test the effectiveness of RBAC configurations.

### Manifest: Scoped RBAC Pattern
```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  namespace: my-app-namespace
  name: pod-reader
rules:
- apiGroups: [""]
  resources: ["pods"]
  verbs: ["get", "watch", "list"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  namespace: my-app-namespace
  name: read-pods
subjects:
- kind: ServiceAccount
  name: my-app-sa
  namespace: my-app-namespace
roleRef:
  kind: Role
  name: pod-reader
  apiGroup: rbac.authorization.k8s.io
```

## 3. Failure Scenarios & Remediation
- **Scenario**: Pod rejected by Admission Controller.
  - **Audit**: Identify the reason in the `events` or the Pod status.
  - **Diagnose**: Run `kubectl describe pod <pod>` and look for Pod Security Admission violations.
  - **Remediate**: Update the `securityContext` of the pod or deployment to comply with the `restricted` profile (e.g., set `runAsNonRoot: true`, `allowPrivilegeEscalation: false`).

- **Scenario**: RBAC `Forbidden` Error.
  - **Audit**: Use `kubectl auth can-i --as=system:serviceaccount:<namespace>:<sa> <verb> <resource>`.
  - **Diagnose**: Identify the missing verb or resource in the `Role` or `ClusterRole`.
  - **Remediate**: Update the `Role` or `RoleBinding` accordingly.

The objective is a cluster that defaults to `restricted` PSS and granular RBAC, where privileged access is the extreme exception, not the norm.
