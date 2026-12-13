# EKS Node Lifecycle & Maintenance
## Principles
Nodes must be replaced, not patched. Use Managed Node Groups.
## Operational Procedures
- Node replacement: Set ASG desired capacity to 2x current, wait for readiness, shrink.
- Patching: Use EKS Managed Node Groups with automated patch upgrades.
