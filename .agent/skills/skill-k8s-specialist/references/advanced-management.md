# Kubernetes Advanced Management: Deep-Dive Reference

This document provides production-grade operational principles, diagnostics, and configurations for high-scale Kubernetes clusters.

## 1. Security & Policy Enforcement
**Do:**
- Enforce the `restricted` Pod Security Profile (PSA) across all production namespaces.
- Use Role Aggregation (`aggregationRule`) in ClusterRoles to maintain modular permissions.
- Implement a default-deny NetworkPolicy (Ingress and Egress) for every namespace.
**Don't:**
- Grant `cluster-admin` access to application service accounts.
- Allow containers to run as `root` (enforce `runAsNonRoot: true`).
- Permit `privileged: true` in any pod security context.

## 2. Cluster Performance & Scalability
**Do:**
- Use VPA recommendations to set realistic resource requests, then HPA for auto-scaling.
- Enforce `topologySpreadConstraints` to ensure high availability across zones.
- Assign critical infrastructure and control-plane components to higher PriorityClasses.
**Don't:**
- Arbitrarily set resource requests/limits without benchmark data.
- Ignore node pressure evictions (always analyze pod density and resource utilization).
- Deploy pods without anti-affinity rules in multi-zone clusters.

## 3. Observability & Auditing
**Do:**
- Stream audit logs to a secure, centralized log management system (e.g., Cloud Logging/Elasticsearch).
- Scrape control plane metrics (controller-manager, scheduler, API server) using Prometheus.
- Correlate K8s events with audit logs for forensic analysis of scheduling failures.
**Don't:**
- Neglect to alert on unexpected `system:masters` API server requests.
- Deploy webhooks without benchmarking their impact on API request latency.
- Run production clusters without resource quotas for namespaces.

## 4. Maintenance & Lifecycle
**Do:**
- Automate node drainage using `kubectl drain` during all maintenance windows.
- Adopt blue/green upgrade patterns for control plane and worker node pools.
- Standardize on `containerd` for robust, high-performance container runtime.
**Don't:**
- Perform manual, ad-hoc patching of cluster worker nodes.
- Ignore control plane upgrade lifecycle planning.
- Run clusters with unsupported or deprecated container runtimes.

## 5. Operational Resilience
**Do:**
- Use `preStop` hooks for graceful application termination to minimize traffic drops.
- Implement explicit readiness/liveness probes tuned for application startup times.
- Enforce namespace isolation using dedicated namespaces and `NetworkPolicies`.
**Don't:**
- Leave application secret data in plain-text config maps; always use SecretStore CSI.
- Ignore ephemeral storage limit warnings from the Kubelet.
- Allow uncontrolled admission controller expansion (always audit latency impact).
