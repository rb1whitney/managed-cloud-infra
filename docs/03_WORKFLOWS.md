# 03: Workflows

## Pull Request Lifecycle
1. **Local Development**:
   - Make changes in `workspaces/<workspace>/`.
   - **Environment Guardrail**: NEVER test untested module changes against production workspaces. Use a sandbox workspace or `terraform workspace new` if supported.
   - Run `task validate` and `pre-commit run --all-files`.
2. **Submission**:
   - Create a Pull Request against `main`.
   - CI triggers: `task validate` and `task plan`.
3. **Approval**:
   - Specialist review (Security + K8s).
   - Human approval required to merge to `main`.
4. **Deployment**:
   - Merge to `main` triggers automated `task apply`.

## Managing New Workspaces
To add a new workspace:
1. Create `workspaces/<new_workspace>/`.
2. Add `main.tf`, `variables.tf`, `providers.tf`.
3. Update `Taskfile.yml` to include the new workspace tasks.
