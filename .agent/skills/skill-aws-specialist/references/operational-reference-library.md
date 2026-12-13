# AWS Operational Reference Library

## Architectural & Provisioning Standards
1. [AWS Well-Architected Framework: Security Pillar](https://docs.aws.amazon.com/wellarchitected/latest/security-pillar/welcome.html)
2. [EKS Best Practices Guide](https://aws.github.io/aws-eks-best-practices/)
3. [IAM Roles for Service Accounts (IRSA) Deep Dive](https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html)
4. [VPC CNI Performance Tuning](https://docs.aws.amazon.com/eks/latest/userguide/cni-custom-network.html)
5. [AWS EKS Security Best Practices](https://docs.aws.amazon.com/eks/latest/userguide/security-best-practices.html)
6. [KMS Key Management Best Practices](https://docs.aws.amazon.com/kms/latest/developerguide/concepts.html)
7. [AWS Transit Gateway Design Patterns](https://docs.aws.amazon.com/vpc/latest/tgw/tgw-design.html)
8. [EKS Control Plane Logging](https://docs.aws.amazon.com/eks/latest/userguide/control-plane-logs.html)
9. [Bottlerocket OS for EKS](https://docs.aws.amazon.com/eks/latest/userguide/bottlerocket.html)
10. [Amazon EKS Add-ons](https://docs.aws.amazon.com/eks/latest/userguide/eks-add-ons.html)
11. [AWS Load Balancer Controller Documentation](https://kubernetes-sigs.github.io/aws-load-balancer-controller/)
12. [Karpenter Autoscaling Architecture](https://karpenter.sh/docs/)
13. [AWS Secrets Store CSI Driver](https://github.com/aws/secrets-store-csi-driver-provider-aws)
14. [VPC Lattice Service Networking](https://docs.aws.amazon.com/vpc-lattice/latest/ug/what-is-vpc-lattice.html)
15. [EKS Node Group Lifecycle Hooks](https://docs.aws.amazon.com/eks/latest/userguide/node-group-lifecycle.html)
EOF

## Engagement Scenarios
| Scenario | Engage Reference |
| :--- | :--- |
| IAM Policy Creation | `iam-hardened.md` |
| VPC CIDR Overlap / Connectivity | `vpc-networking.md` |
| S3 Bucket Security Audit | `s3-security.md` |
| Node Registration Failure | `eks-node-lifecycle.md` |
