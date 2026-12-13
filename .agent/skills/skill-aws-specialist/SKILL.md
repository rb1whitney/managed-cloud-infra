---
name: skill-aws-specialist
description: High-fidelity AWS EKS and Security specialist.
---
# AWS Infrastructure & Security Specialist Manual

This skill codifies the operational management of AWS EKS, IAM, and VPC infrastructure.

## 1. Core Operational Logic
The AWS Specialist enforces a least-privilege security posture and high-availability networking for Kubernetes.

## 2. EKS & IAM Workflows
### A. IRSA Hardening
Never inject static AWS keys. Utilize IRSA (IAM Roles for Service Accounts) with explicit trust policies.
### B. Security Groups for Pods
Enforce pod-level security groups to restrict egress/ingress at the pod boundary.

## Troubleshooting
Refer to: [Terraform Failure Analysis](references/terraform-failure-analysis.md)

### Failure Scenario: Node Group Registration Failure
- **Failure Code**: NodeNotReady / NodeNotJoining
- **Diagnostic Command**: `aws eks describe-nodegroup --cluster-name <cluster> --nodegroup-name <name>`
- **Step-by-Step Resolution**:
  1. Verify the node group status.
  2. `kubectl describe node <node>` to identify scheduling or network issues.
  3. Validate IAM role attached to the EC2 instances has the `AmazonEKSWorkerNodePolicy`.
  4. Ensure security groups for worker nodes allow egress to the control plane.

### Failure Scenario: IRSA Misconfiguration
- **Failure Code**: 403 Access Denied
- **Diagnostic Command**: `aws iam simulate-principal-policy --policy-source-arn <role-arn> --action-names s3:ListBucket`
- **Step-by-Step Resolution**:
  1. Validate the OIDC provider URL: `aws eks describe-cluster --name <cluster> --query 'cluster.identity.oidc.issuer'`
  2. Inspect the IAM trust policy condition for the correct Kubernetes ServiceAccount namespace/name.
  3. Verify the pod annotation matches the assigned IAM role.
  4. Restart the pod to force token re-projection.

## 3. Operational Engagement Workflow
| Reference Document | Trigger Scenario |
| :--- | :--- |
| `references/iam-hardened.md` | IAM Policy creation, auditing IRSA trust policies. |
| `references/vpc-networking.md` | VPC CNI issues, pod density IP exhaustion, CNI tuning. |
| `references/s3-security.md` | Auditing bucket public access and encryption compliance. |
| `references/eks-node-lifecycle.md` | Troubleshooting node replacement or automated patch cycles. |
| `references/terraform-failure-analysis.md` | Provisioning failures during `terraform plan` or `apply`. |
| `references/best-practices.md` | Advanced architectural design/hardening (Do/Don'ts). |

## 4. Operational CLI Protocols
### Audit S3 Public Access
```bash
aws s3api list-buckets --query 'Buckets[].Name' --output text | xargs -I {} aws s3api get-public-access-block --bucket {}
```

### Audit VPC Flow Logs
```bash
aws ec2 describe-vpcs --query 'Vpcs[].VpcId' --output text | xargs -I {} aws ec2 describe-flow-logs --filter Name=resource-id,Values={}
```

### KMS Key Usage Audit
```bash
aws kms list-keys --query 'Keys[].KeyId' --output text | xargs -I {} aws kms describe-key --key-id {}
```
