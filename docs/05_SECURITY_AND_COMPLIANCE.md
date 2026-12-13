# 05: Security & Compliance

## Security Principles
- **Least Privilege**: All IAM roles utilize explicit constraints.
- **Identity Enforcement**: GKE workload identity is mandatory for all clusters.
- **Supply Chain Security**: Binary Authorization is enforced for all GKE deployments.
- **Automated Scanning**: All IaC code is scanned by Trivy and Gitleaks via pre-commit hooks.

## Compliance
- All infrastructure must satisfy the factory's automated `fin_sentinel_compliance` checks. **Local Verification**: Run `task finops:audit` or execute the sentinel CLI locally against your generated plan file to avoid CI failures.
- Regularly audit `runbooks/` for incident response procedures.

## Hardening Checklist
- [x] Workspace Isolation
- [x] Provider Hardening (`assume_role`)
- [x] GKE Binary Authorization
- [x] IAM Condition Enforcement
