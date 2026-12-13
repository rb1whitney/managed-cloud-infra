#!/bin/bash
# High-fidelity AWS EKS and Security Audit
set -euo pipefail

# 1. Check for Public S3 Buckets
echo "[*] Checking for public S3 buckets..."
buckets=$(aws s3api list-buckets --query 'Buckets[].Name' --output text)
for bucket in $buckets; do
  public=$(aws s3api get-public-access-block --bucket $bucket 2>/dev/null || echo "BlockPublicAcls=false")
  if [[ $public == *"false"* ]]; then
    echo "[!] Bucket $bucket might have public access."
  fi
done

# 2. Check VPC Flow Logs
echo "[*] Auditing VPC Flow Logs..."
vpcs=$(aws ec2 describe-vpcs --query 'Vpcs[].VpcId' --output text)
for vpc in $vpcs; do
  flow_logs=$(aws ec2 describe-flow-logs --filter Name=resource-id,Values=$vpc --query 'FlowLogs' --output text)
  if [ -z "$flow_logs" ]; then
    echo "[!] VPC $vpc has no flow logs."
  fi
done

# 3. Check for overly permissive Security Group rules
echo "[*] Auditing SG ingress..."
aws ec2 describe-security-group-rules --query 'SecurityGroupRules[?CidrIpv4==`0.0.0.0/0` && IpProtocol==`-1`]' --output table

echo "[+] Audit complete."
