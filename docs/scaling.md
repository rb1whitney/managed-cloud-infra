# Scaling roadmap

Built for a few clusters on purpose. Each step below has a trigger; until it happens, the step only adds cost and
moving parts.

| Step | Trigger | Why not now |
|---|---|---|
| Clean up leftover test load balancers on a schedule, from outside the cluster and by tag | before the cross-cloud test runs without a person watching | the test removes its own, unless it is killed halfway |
| Run the cross-cloud checks all the time and alert on them | real traffic uses the link | nothing depends on it yet |
| Roll changes out in waves: one cluster, some, then all | a third cluster | with two, the first one is the trial |
| One identity hub (SPIFFE/SPIRE or a shared OIDC issuer) with rules by environment and service | 4 to 5 linked clusters | two clusters need one trust link each way, and a hub is one more critical service to run |
| Policies on the whole organization (AWS SCPs, GCP organization policies) | the accounts join an AWS and a GCP organization | they cannot exist without one |
| Private connection between the clouds (VPN or interconnect) | public traffic is not allowed, or egress cost passes its fixed price | it is billed every month, used or not |
| Compliance scans fed by change events instead of full scans | a scan takes too long, or changes between two scans matter | a full scan of a few accounts is simpler and misses nothing |

Settings that an account or project has only one of already live in the bootstrap workspaces, and
`tests/test_account_layer.py` keeps them there.
