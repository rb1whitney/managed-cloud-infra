#!/bin/bash
# High-fidelity GKE Security Audit
set -euo pipefail

echo "[*] Auditing Binary Authorization..."
# Fetch all clusters, check BinAuth status using jq
clusters=$(gcloud container clusters list --format="json")
echo "$clusters" | jq -r '.[] | "Cluster: " + .name + ", BinAuth: " + (.binaryAuthorization.enabled | tostring)'

echo "[*] Auditing Workload Identity..."
for cluster in $(echo "$clusters" | jq -r '.[].name'); do
    zone=$(echo "$clusters" | jq -r --arg name "$cluster" '.[] | select(.name==$name) | .zone')
    workload_pool=$(gcloud container clusters describe "$cluster" --zone "$zone" --format="value(workloadIdentityConfig.workloadPool)")
    if [ -z "$workload_pool" ]; then
        echo "[!] Cluster $cluster has Workload Identity DISABLED."
    else
        echo "[+] Cluster $cluster has Workload Identity pool: $workload_pool"
    fi
done

echo "[+] Security Audit complete."
