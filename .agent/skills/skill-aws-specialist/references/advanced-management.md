# AWS Advanced Infrastructure Management: Deep-Dive

## 1. EKS Cluster Provisioning
**Do:**
- Use official EKS blueprints for standard cluster creation to ensure compliance.
- Enable control plane logging immediately for production clusters.
- Standardize on Bottlerocket OS to reduce attack surface and operational overhead.
- Version control all Terraform modules to ensure infrastructure immutability.
**Don't:**
- Provision clusters with public API endpoints; always enforce private access.
- Deploy node groups without explicit tagging for FinOps visibility.
- Mix managed and self-managed node groups unnecessarily.

## 2. Autoscaling & Performance
**Do:**
- Implement Karpenter for dynamic, just-in-time capacity provisioning.
- Enable `ENABLE_PREFIX_DELEGATION` in VPC CNI for high pod density.
- Monitor API server throttling metrics in CloudWatch regularly.
**Don't:**
- Rely on default Cluster Autoscaler settings for highly variable workloads.
- Arbitrarily set large resource requests/limits on pods without benchmark data.
- Ignore node readiness probe timing, leading to traffic loss during scaling.

## 3. Security Hardening
**Do:**
- Inject secrets via AWS Secrets Store CSI driver; never use plain-text manifests.
- Enforce KMS CMK for EBS volumes and Secrets encryption.
- Apply strict least-privilege IAM policies to EKS node roles.
**Don't:**
- Allow `0.0.0.0/0` ingress on security groups without explicit justification.
- Assign public IPs to EKS worker node interfaces.
- Rely on broad AWS-managed policies for fine-grained application access.

## 4. Networking & Connectivity
**Do:**
- Use VPC Lattice for cross-cluster communication to minimize network complexity.
- Enable VPC Flow Logs across all subnets for traffic visibility.
- Implement security groups for pods to restrict traffic between namespaces.
**Don't:**
- Create overlapping CIDR blocks between AWS and other cloud regions.
- Use wide-open VPC peering if a more constrained alternative (PrivateLink/Lattice) exists.
- Bypass VPC CNI performance tuning for high-traffic services.

## 5. Lifecycle Management
**Do:**
- Automate AMI patching via Systems Manager Automation.
- Perform blue/green node pool upgrades to minimize application downtime.
- Audit IAM trust policies for OIDC provider consistency.
**Don't:**
- Perform manual cluster node patching or in-place updates.
- Ignore EKS control plane API server latency trends.
- Allow IAM roles to accumulate stale, unused permissions over time.
