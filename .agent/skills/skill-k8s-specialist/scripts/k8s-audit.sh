#!/bin/bash
# Validate Pod Security Admission in all namespaces
echo "Auditing Namespace PSS enforcement..."
kubectl get namespaces -o json | jq -r '.items[] | .metadata.name + ":" + .metadata.labels."pod-security.kubernetes.io/enforce"'

# Check for privileged pods
echo "Checking for privileged pods..."
kubectl get pods --all-namespaces -o json | jq '.items[] | select(.spec.containers[].securityContext.privileged==true) | .metadata.name'
