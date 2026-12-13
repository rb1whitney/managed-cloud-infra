# AWS Infrastructure Best Practices

## EKS Cluster Provisioning
**Do:**
- Use official EKS blueprints for standard cluster creation to ensure compliance with factory standards.
- Enable control plane logging for all production clusters immediately upon provisioning.
- Use Bottlerocket OS for worker nodes to minimize attack surface and operational overhead.

**Don't:**
- Provision EKS clusters with public API server endpoints; always use private endpoints with VPC peering or VPN for access.
- Use custom AMIs without maintaining a robust, automated patching lifecycle.
- Manual node management; rely on EKS Managed Node Groups or Karpenter for lifecycle automation.

## VPC Networking & Connectivity
**Do:**
- Enable `ENABLE_PREFIX_DELEGATION` in VPC CNI for improved IP density in high-density pod environments.
- Use VPC Lattice for secure, service-to-service communication across VPC boundaries, avoiding complex peering meshes.
- Enforce Flow Logs on all VPC subnets for auditability and incident investigation.

**Don't:**
- Assign public IPs to worker nodes.
- Overlap CIDR blocks across VPCs, which causes routing asymmetricity during cross-cloud connectivity.
- Use Security Groups for Pods without strict ingress/egress validation.

## IAM & Least Privilege
**Do:**
- Always enforce OIDC-based IRSA for pod-level identity; static AWS keys are prohibited in code or manifests.
- Audit IAM policies for wildcards `*`; enforce resource-specific ARNs and condition blocks.
- Use KMS Customer Managed Keys (CMK) for EBS volume encryption and Secrets encryption in EKS.

**Don't:**
- Rely on broad AWS-managed policies for fine-grained application access.
- Use long-lived credentials for CI/CD runners (use OIDC).
- Bypass KMS encryption for any data-at-rest within the EKS ecosystem.
