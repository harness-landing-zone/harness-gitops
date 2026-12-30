# Team delivery

Platform reviews the [bootstrap ApplicationSets](bootstrap/), the
[bootstrap project](../fleet/bootstrap-projects/bu1.yaml)
and [namespace grants](../fleet/tenancy/spoke-staging/spoke-staging.yaml).
Team members contribute workload records and application manifests inside
their approved team directories.

## Roll out Staging

Start after [spoke verification](../workshop/2-clusters/README.md#add-and-verify-a-spoke).
The example is disabled by default. For a fresh Staging rollout, Platform
reviews and manually syncs the following hub Applications with pruning off.

| Order | Application | Verify before continuing |
|---|---|---|
| 1 | `hub-cluster-bu1-bootstrap-project` | The hub AppProject allows only ApplicationSets in the approved agent namespace. |
| 2 | `spoke-staging-workload-access-eso` | The second ESO controller watches `workload-agent`. |
| 3 | `spoke-staging-workload-access` | Team namespaces and deployers exist. The scoped destination store and ExternalSecret are Ready. |
| 4 | `spoke-staging-tenancy` | Team projects, repository and both Harness mappings are ready. |
| 5 | `spoke-staging-devex-bootstrap` | Team A and Team B ApplicationSets exist in `workload-agent`. |

The tenant agent generates `team-a-spoke-staging-hello` in project `team-a`
from the [Hello record](workloads/team-a/spoke-staging/hello.yaml).
Review its destination and manually sync it. Verify the application in
`bu1/team_a` and check the rollout.

```bash
kubectl --context k3d-hga-spoke-staging -n team-a-staging rollout status deployment/hello --timeout=5m
```

## Add a workload

Use `workloads/<team>/<cluster_key>/<name>.yaml`. The record selects a name,
an approved namespace and a directory under `apps/<team>/`. The protected
template selects the team project, the registered server and the repository.
Review changes to the template as administrative changes.

Each destination gets only its own records. Team B starts with none. The
[Hello manifests](apps/team-a/staging/) use Staging's namespace explicitly.
Prepare matching manifests before targeting a different namespace.
