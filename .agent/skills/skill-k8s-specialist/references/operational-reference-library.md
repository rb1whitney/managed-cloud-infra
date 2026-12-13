# Kubernetes Operational Reference Library

## Architectural & Provisioning Standards
1. [Kubernetes Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/)
2. [Pod Security Admission (PSA) Guide](https://kubernetes.io/docs/concepts/security/pod-security-admission/)
3. [Kubernetes RBAC Best Practices](https://kubernetes.io/docs/reference/access-authn-authz/rbac/)
4. [Network Policies Documentation](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
5. [Kubernetes API Server Auditing](https://kubernetes.io/docs/tasks/debug-application-cluster/audit/)
6. [Horizontal Pod Autoscaler Guide](https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/)
7. [Vertical Pod Autoscaler Documentation](https://github.com/kubernetes/autoscaler/tree/master/vertical-pod-autoscaler)
8. [Kubernetes Resource Quotas](https://kubernetes.io/docs/concepts/policy/resource-quotas/)
9. [Admission Controllers Reference](https://kubernetes.io/docs/reference/access-authn-authz/admission-controllers/)
10. [Kubernetes Service Account Token Projection](https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/#service-account-token-volume-projection)
11. [Kubelet Security Configuration](https://kubernetes.io/docs/tasks/administer-cluster/kubelet-config-file/)
12. [Kubernetes Cluster Autoscaler Tuning](https://github.com/kubernetes/autoscaler/tree/master/cluster-autoscaler)
13. [Topology Spread Constraints](https://kubernetes.io/docs/concepts/scheduling-eviction/topology-spread-constraints/)
14. [Container Runtime Interface (CRI) Standards](https://kubernetes.io/docs/concepts/architecture/cri/)
15. [Kubernetes Audit Log Aggregation](https://kubernetes.io/docs/tasks/debug-application-cluster/audit/#log-aggregation)
EOF

## Engagement Scenarios
| Scenario | Engage Reference |
| :--- | :--- |
| Pod Rejected by PSA | `pod-security.md` |
| RBAC Forbidden/403 Errors | `rbac-hardening.md` |
| Webhook Latency Spikes | `admission-controller-latency.md` |
| Network Policy Enforcement | `network-policies.md` |
