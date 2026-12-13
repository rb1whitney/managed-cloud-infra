# Pod Security Admission (PSA) Enforcement
## Principle
Restricted profile is the standard. Default-deny.
## Auditing
- Check namespace labels: `kubectl get ns <ns> --show-labels`
- Look for `pod-security.kubernetes.io/enforce=restricted`
