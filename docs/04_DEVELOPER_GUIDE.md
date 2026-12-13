# 04: Developer Guide

## Developer Golden Path
Creating new infrastructure shouldn't be a chore. Follow this pattern for a "Zero-Error" contribution:

1.  **Draft**: Create your module in `modules/`. Keep it small and focused.
2.  **Verify**: Run `tflint` inside your module. Fix the warnings—they're there to save you from `terraform apply` failures.
3.  **Compose**: Add your module to a composition in `compositions/`. This is where you wire up dependencies.
4.  **Local Test**: Use a sandbox workspace. Run `task plan`. If it's green locally, you're 90% done.
5.  **Submit**: Open your PR. Our CI will handle the final formal verification.

## Module Structure
- `compositions/`: High-level service compositions (e.g., `aws-global-sre`).
- `modules/`: Granular, reusable infrastructure blocks (networking, compute, iam).

## Adding Infrastructure
1. Define granular modules in `modules/<provider>/<domain>/`.
2. Compose modules into a composition in `compositions/`.
3. Reference the composition from `workspaces/common/` or specific provider workspaces.

## Testing
- Run `pre-commit` to catch linting/security errors early.
- **Local Validation**: Run `terraform validate` and `tflint` within the specific module directory before running global tasks.
- Add regression tests (e.g., Terratest) if adding new policy or governance logic.
