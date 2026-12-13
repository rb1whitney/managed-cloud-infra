# RBAC Least Privilege

## Principle
Apply least privilege. Default to restricted PSA profiles. Never use cluster-admin.

## Audit Workflow
1. Identify overly broad roles: kubectl get clusterroles -o json | jq '.items[] | select(.rules[].verbs[]=="*")'
2. Audit service account permissions: kubectl auth can-i <verb> <resource> --as=system:serviceaccount:<namespace>:<sa>
