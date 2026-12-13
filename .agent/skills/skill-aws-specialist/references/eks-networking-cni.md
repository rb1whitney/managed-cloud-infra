# EKS Networking & VPC CNI Deep Dive
## Principles
EKS pods require native VPC connectivity via the VPC CNI plugin.
## Configuration
- ENABLE_PREFIX_DELEGATION: Set to true for high density.
- Max Pods per node calculation: formula based on instance type NICs.
## Troubleshooting
- Symptom: Pods in Pending state. Diagnosis: Check CNI logs in `kube-system` namespace. Check IP address availability in subnets.
