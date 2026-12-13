# AWS VPC Networking & EKS Connectivity

## Principle
EKS networking must be isolated and high-performance.

## Patterns
- **VPC CNI**: Use ENABLE_PREFIX_DELEGATION for improved IP density.
- **Security Groups for Pods**: Assign security groups at the pod level to minimize attack surface between services.
- **Private API Server**: Access EKS API via PrivateLink/Private Endpoints.

## Troubleshooting
- **Pod Connectivity**: kubectl get pods -n kube-system -l k8s-app=aws-node (Verify VPC CNI).
- **Security Group Audit**: Use the provided scripts/eks-node-audit.sh to check for 0.0.0.0/0 ingress/egress.
