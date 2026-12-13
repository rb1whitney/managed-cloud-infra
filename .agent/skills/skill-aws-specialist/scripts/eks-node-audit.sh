#!/bin/bash
# Validate EKS node security groups and egress
echo "Checking node group egress for permissive rules..."
for sg in $(aws eks describe-nodegroup --cluster-name $1 --nodegroup-name $2 --query 'nodegroup.remoteAccess.securityGroups' --output text); do
  aws ec2 describe-security-group-rules --filter Name=group-id,Values=$sg --query 'SecurityGroupRules[?CidrIpv4==`0.0.0.0/0` && IpProtocol==`-1`]'
done
