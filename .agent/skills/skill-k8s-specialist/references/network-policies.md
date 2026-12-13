# Network Policy Hardening

## Principle
Default Deny All Egress/Ingress. Explicitly whitelist necessary communication paths only.

## Implementation
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-all
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  - Egress
