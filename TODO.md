# TODO

## Cross-cloud link (`enable_cross_cloud`, see docs/cross_cloud.md)

- [ ] Test GKE to EKS mutual TLS. It needs an AWS account that may create load balancers; until AWS Support lifts
      that limit, use `--unreachable aws`, which reports the direction as not tested.
- [ ] Repeat the live EKS to GKE run in full. In the last complete run one connection timed out on a new load
      balancer. `bin/xcloud_mtls.py` now retries network failures, but only the unit tests have proven that.
- [ ] One command for everything: apply both workspaces, pass each issuer to the other side, install the AWS Load
      Balancer Controller, run the test, and optionally spin down again.
- [ ] Use the sidecar for real services. Today it only carries the test workload, with certificates made per run.

## GCP deployment bugs found on a live cluster

- [ ] Default plan has no outbound HTTPS rule, so nodes cannot pull images. `enable_cross_cloud` adds one.
- [ ] `bin/bootstrap_gcp_mesh.sh` expects the service account `three-service-mesh-eso-wi`; Terraform creates
      `three-service-me-dev-eso-wi`.
- [ ] External Secrets: manifests use secret names without the prefix that the IAM condition requires, and that
      condition compares the project ID where Secret Manager appears to use the project number.
- [ ] The `cloud-boot-app` NetworkPolicy blocks what managed Cloud Service Mesh needs: node-local DNS, the metadata
      server, and 443 to Google APIs.
- [ ] The chart bucket used by the `istio-gateway` app has an empty index and missing charts.
- [ ] `bin/verify_deployment.py gcp` fails at the gateway's redirect from HTTP to HTTPS unless given `--gateway-url`.
- [ ] The Istio 5xx alert policy is created before its metric is ready, so a first apply fails. A second one works.
- [ ] After a full destroy, the KMS key ring and keys must be imported before the next apply.
- [ ] Add tests for two checks in `bin/verify_deployment.py` that can be removed unnoticed: the exact 403, and a
      sidecar that is present but not ready.
- [ ] Prove on GCP that the verifier notices loosened mTLS or authorization rules.

## Before merging

- [ ] Merge the verifier changes from the branch `solve/gcp-parity-helium`.
