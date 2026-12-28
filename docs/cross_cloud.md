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

Before the first apply, set `enable_cross_cloud = true` in `workspaces/aws-bootstrap` and `workspaces/gcp-bootstrap` too,
and apply both. That lets each deployer set up trust in the other cloud, which it may not do otherwise.

1. The GKE issuer is known in advance:
   `https://container.googleapis.com/v1/projects/<project>/locations/<region>/clusters/<name>`.
   Set it with `enable_cross_cloud = true` in the AWS workspace and apply.
2. Read `cross_cloud.oidc_issuer` from the AWS outputs, set it as `cross_cloud_eks_issuer` with
   `enable_cross_cloud = true` in the GCP workspace, and apply.

**Outbound connections drop once.** The peer admits one fixed address, so the GCP network moves from automatic to
reserved outbound addresses, and moves back when you turn the link off. To choose the moment, set `reserve_nat_ip = true`
on its own during a quiet period and leave it on. With an existing network (`network_id`), list its outbound addresses in
`cross_cloud_egress_ips`.

If an apply stops because something already exists, import it instead of deleting it:

- **AWS, "EntityAlreadyExists":** the account already trusts that GKE issuer. IAM allows one provider per issuer.
- **GCP, identity pool:** a deleted pool keeps its name for 30 days. Run `gcloud iam workload-identity-pools undelete`,
  then import it.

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

All of these are off by default. They act on the **whole account or project**, so they live in the bootstrap
workspaces, which run once per account. Cluster applies cannot change them.

| Toggle | Where | Effect | Turning it off |
|---|---|---|---|
| `enable_account_baseline` | `workspaces/aws-bootstrap` | CloudTrail in every region, GuardDuty in this one | logging stops; the log bucket stays |
| `enable_guardduty_eks_runtime` | `workspaces/aws-bootstrap` | GuardDuty also watches the EKS clusters in this region | that detection stops |
| `enable_s3_account_block` | `workspaces/aws-bootstrap` | no bucket in the account can be public | buckets with public settings are public again |
| `enable_binauthz_enforcement` | `workspaces/gcp-bootstrap` | only images listed in `image_policy.tf` there may run | every image may run; an older policy is not restored |
| `restrict_default_node_account` | `workspaces/gcp-bootstrap` | the default compute account loses every role except the node roles | nothing comes back |

**CloudTrail and GuardDuty.** The first copy of management events is free. If the account already has a trail, a second
one is billed per event, so leave this off. GuardDuty is billed by usage after its trial. A region holds one detector:
import an existing one as `aws_guardduty_detector.main[0]`. Deleting the detector deletes its findings. Terraform refuses
to delete a log bucket that holds logs; in a throwaway account, apply `allow_audit_log_deletion = true` before the
destroy.

**Public buckets.** List the ones you publish on purpose before you turn on `enable_s3_account_block`; it closes them.

**Default compute account.** If other workloads in the project run as it, give them their own account first. To go back,
grant the old role yourself, for example `roles/editor`. The node roles are always granted, so nodes keep working either
way.

**Image allowlist.** A project has one policy, and this replaces it. Save the old one, then start with a dry run:

```bash
gcloud container binauthz policy export > binauthz-before.yaml   # restore with: policy import
kubectl get pods -A -o jsonpath='{range .items[*].spec.containers[*]}{.image}{"\n"}{end}' | sort -u
```

1. Apply with `enable_binauthz_enforcement = true` and `binauthz_dry_run = true`. Nothing is blocked yet.
2. Restart the workloads and read what would have been blocked in the audit log. A pod is checked when it starts, so a
   missing image can otherwise surface days later.
3. Add what is missing to `binauthz_extra_images`, then set `binauthz_dry_run = false`.

### Moving from an earlier version

Skip this if nothing is deployed. Earlier versions kept the GuardDuty detector and the Temporal image policy in the
cluster workspaces. The next apply there would **delete** them, with all GuardDuty findings, or allow every image again.
To keep them:

1. Before you apply, make Terraform forget them. This changes only the state. Leave out what
   `terraform state list` does not show:

```bash
terraform -chdir=workspaces/aws state rm \
  module.aws_composition.module.aws_infra.aws_guardduty_detector_feature.eks_audit_logs \
  module.aws_composition.module.aws_infra.aws_guardduty_detector_feature.eks_runtime_monitoring \
  module.aws_composition.module.aws_infra.aws_guardduty_detector.eks
terraform -chdir=workspaces/gcp state rm \
  module.gcp_composition.module.gcp_infra.google_binary_authorization_policy.temporal_allowlist
```

2. Set the toggles in the bootstrap workspace, then import what exists before you apply it:

```bash
terraform -chdir=workspaces/aws-bootstrap import 'aws_guardduty_detector.main[0]' <detector-id>
terraform -chdir=workspaces/gcp-bootstrap import 'google_binary_authorization_policy.image_allowlist[0]' <project-id>
```

3. Apply the cluster workspaces. The plan must not destroy either of them.

Temporal images are now allowed by `allow_temporal_images` in `workspaces/gcp-bootstrap`;
`enable_temporal_binauthz_allowlist` only opens outbound HTTPS.

## Before going live

- [ ] Read both plans in full. Stop at any `destroy` or `replace` you cannot explain.
- [ ] Run `bin/xcloud_mtls.py clusters` with both sides reachable. Mutual TLS from GKE to EKS has not been tested live yet,
      because the test account could not create a load balancer.
- [ ] Finish the image allowlist dry run with every platform app running.
- [ ] Turn on `restrict_default_node_account`, unless something else needs that account's roles.
- [ ] For staging or prod, turn on `enable_account_baseline` and `enable_guardduty_eks_runtime` in `workspaces/aws-bootstrap`.
      Those environments used to switch GuardDuty on by themselves; they no longer do.
- [ ] Set a budget alert in both accounts.
- [ ] Keep the exported policy and the Terraform state where a second person can reach them.

What to change as the number of clusters grows is in [scaling.md](scaling.md).
