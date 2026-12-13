# Terraform AWS Provisioning: Failure Analysis

## Common Failure Scenarios

### 1. IAM Role/Policy Dependency Cyclic Reference
- **Symptom**: `terraform apply` fails with cyclic dependency error between IAM role and policy attachment.
- **Diagnostic**: `terraform graph | dot -Tpng > graph.png` to visualize the cycle.
- **Resolution**: Introduce an explicit `depends_on` in the role resource or refactor into a monolithic policy attachment within the role resource if possible.

### 2. EKS Cluster Creation Timeout
- **Symptom**: `aws_eks_cluster` hangs for 20+ minutes and fails.
- **Diagnostic**: Check `aws cloudwatch logs describe-log-streams --log-group-name /aws/eks/<cluster>/cluster`. Look for API server reachability issues.
- **Resolution**: Verify that the VPC subnets have necessary NAT gateway routing and that security groups allow 443 egress from control plane.

### 3. S3 Bucket Policy Malformed
- **Symptom**: `Error putting S3 policy: MalformedPolicy`.
- **Diagnostic**: Use `aws iam simulate-custom-policy` or validate the JSON structure against the IAM policy grammar.
- **Resolution**: Ensure bucket ARN includes `/*` for resource actions, or correct principal formatting.
