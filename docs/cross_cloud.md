# Connecting the EKS and GKE clusters

`enable_cross_cloud` links the two accounts. It is off by default on both sides.

| | AWS workspace | GCP workspace |
|---|---|---|
| Input | `cross_cloud_gke_issuer` | `cross_cloud_eks_issuer` |
| Trusts | one GKE service account | one EKS service account |
| Grants | read one marker secret | read one marker object |
| Also | | fixed outbound address, outbound HTTPS |

The trusted service account is always `xcloud-mtls/xcloud-mtls`. It swaps its short-lived cluster token for
access to the other account, so neither cloud stores a key for the other.

## Turn it on

A project bootstrapped before this feature needs `workspaces/gcp-bootstrap` applied again first, to give the deployer
`roles/iam.workloadIdentityPoolAdmin`. **That apply also strips the default compute account**: read
[Related hardening](#related-hardening) and check the plan before you approve it.

1. The GKE issuer is known in advance:
   `https://container.googleapis.com/v1/projects/<project>/locations/<region>/clusters/<name>`.
   Set it with `enable_cross_cloud = true` in the AWS workspace and apply.
2. Read `cross_cloud.oidc_issuer` from the AWS outputs, set it as `cross_cloud_eks_issuer` with
   `enable_cross_cloud = true` in the GCP workspace, and apply. The deployer needs
   `roles/iam.workloadIdentityPoolAdmin`, which `workspaces/gcp-bootstrap` grants.

A deleted identity pool keeps its name for 30 days. After a destroy, undelete it with
`gcloud iam workload-identity-pools undelete` and import it before turning the toggle on again.

## Test it

```bash
bin/xcloud_mtls.py local   # both sides in podman, no cloud

terraform -chdir=workspaces/aws output -json cross_cloud > aws.json
terraform -chdir=workspaces/gcp output -json cross_cloud > gcp.json
bin/xcloud_mtls.py --output evidence.json clusters \
  --aws-kubeconfig <file> --gcp-kubeconfig <file> --aws-facts aws.json --gcp-facts gcp.json
```

The cloud test creates the namespace `xcloud-mtls` and one public load balancer per side, which admits only the
other cluster's outbound address, and removes them at the end. AWS needs the AWS Load Balancer Controller. It checks,
both ways:

- an Envoy sidecar on each side connects over mutual TLS 1.3 and names its caller correctly
- no certificate, the wrong CA, the wrong identity, an expired certificate and plain HTTP are refused
- the workload reads the other account's marker, but not another secret
- another service account, or a token meant for someone else, cannot log in

A refusal counts only if the correct credential worked in the same run, so an unreachable peer is never a pass. If an
account cannot create load balancers, `--unreachable aws` tests the rest and reports that direction as not tested; the
run still fails.

## Related hardening

| Toggle | Where | Effect |
|---|---|---|
| `enable_account_baseline` | AWS workspace | account-wide S3 public access block, CloudTrail, GuardDuty |
| `enable_binauthz_enforcement` | GCP workspace | only images listed in `modules/gcp/binauthz.tf` may run |
| `restrict_default_node_account` | `workspaces/gcp-bootstrap`, on by default | GKE nodes lose Editor and get only the node roles |

`restrict_default_node_account` removes every role from the default compute account before granting the node roles. If
other workloads in the project run as that account, give them their own account first. **Turning it off does not undo
it:** the old roles stay gone and the node roles go too, so nodes can no longer pull images. To go back, grant the
account its roles yourself, for example `roles/editor`, before you turn the toggle off.

`enable_binauthz_enforcement` blocks a pod the next time it starts, not when you apply, so a missing image can surface
days later. Compare what runs now with the list first, and add the rest with `binauthz_extra_images`:

```bash
kubectl get pods -A -o jsonpath='{range .items[*].spec.containers[*]}{.image}{"\n"}{end}' | sort -u
```

The platform images on the list were read from the pinned charts; enforcement has not yet been tested on a live cluster
with every platform app running.
