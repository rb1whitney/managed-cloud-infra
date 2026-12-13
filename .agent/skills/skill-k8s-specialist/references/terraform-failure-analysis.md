# Terraform K8s Provisioning: Failure Analysis

## Common Failure Scenarios

### 1. Provider Configuration Mismatch
- **Symptom**: `Error: Failed to get shared config file`.
- **Diagnostic**: Check `~/.kube/config` and verify Terraform `provider "kubernetes"` configuration blocks match the current context.
- **Resolution**: Pass `config_path` explicitly in the provider block if not using default `~/.kube/config`.

### 2. Manifest Schema Validation Error
- **Symptom**: `Error: Unable to parse manifest`.
- **Diagnostic**: `kubectl apply --dry-run=client -f <file>` to validate syntax outside of Terraform.
- **Resolution**: Fix structural issues in the manifest YAML.

### 3. Namespace Resource Quota Conflict
- **Symptom**: `Forbidden: exceeded quota`.
- **Diagnostic**: `kubectl get resourcequotas -n <namespace>`
- **Resolution**: Increase namespace quota or reduce resource requests in the Terraform workload definition.
