# TODO

## Cross-cloud link (`enable_cross_cloud`, see docs/cross_cloud.md)

- [ ] Test GKE to EKS mutual TLS. It needs an AWS account that may create load balancers; until AWS Support lifts
      that limit, use `--unreachable aws`, which reports the direction as not tested.
- [ ] Repeat the live EKS to GKE run in full. In the last complete run one connection timed out on a new load
      balancer. `bin/xcloud_mtls.py` now retries network failures, but only the unit tests have proven that.
- [ ] One command for everything: apply both workspaces, pass each issuer to the other side, install the AWS Load
      Balancer Controller, run the test, and optionally spin down again.
- [ ] Outbound HTTPS is open to every address and logged. Narrow it to Google, AWS and the image registries.
- [ ] Use the sidecar for real services. Today it only carries the test workload, with certificates made per run.

## GCP deployment bugs found on a live cluster

- [ ] Default plan has no outbound HTTPS rule, so nodes cannot pull images. `enable_cross_cloud` adds one.
- [ ] The `cloud-boot-app` NetworkPolicy blocks what managed Cloud Service Mesh needs: node-local DNS, the metadata
      server, and 443 to Google APIs.
- [ ] The chart bucket used by the `istio-gateway` app has an empty index and missing charts.
- [ ] The Istio 5xx alert policy is created before its metric is ready, so a first apply fails. A second one works.
- [ ] After a full destroy, the KMS key ring and keys must be imported before the next apply.
- [ ] Add tests for two checks in `bin/verify_deployment.py` that can be removed unnoticed: the exact 403, and a
      sidecar that is present but not ready.
- [ ] Prove on GCP that the verifier notices loosened mTLS or authorization rules.

## Before merging

- [ ] Merge the branch `solve/gcp-parity-helium`: the verifier over HTTPS, and GCP secret names that External Secrets may read.
