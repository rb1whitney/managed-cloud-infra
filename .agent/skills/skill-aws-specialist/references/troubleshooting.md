# AWS Troubleshooting Guide (K8s Focused)

## 1. EKS API Server Throttling
- **Symptom**: `kubectl` commands timeout; high API latency in CloudWatch.
- **Diagnose**: `aws cloudwatch get-metric-data --query 'MetricDataResults[0].Values' --metric-name APIRequests --namespace AWS/EKS`
- **Remediate**: Scale cluster controller plane resources if using self-managed, or monitor throttling metrics to optimize operator frequency.

## 2. VPC CIDR Exhaustion
- **Symptom**: Pods fail to schedule with `FailedCreatePodSandBox` errors.
- **Diagnose**: `aws ec2 describe-subnets --subnet-ids <id> --query 'Subnets[0].AvailableIpAddressCount'`
- **Remediate**: Add secondary CIDR to VPC or expand subnets.

## 3. Transit Gateway Route Propagation Failure
- **Symptom**: Pods in AWS cannot reach services in GCP.
- **Diagnose**: `aws ec2 get-transit-gateway-route-table-routes --transit-gateway-route-table-id <id>`
- **Remediate**: Re-enable route propagation on the TGW attachment.
