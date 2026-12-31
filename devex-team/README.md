# Developer Experience (DevEx) on Staging

DevEx proposes team access in the [Staging team list](bootstrap/teams-bootstrap/staging-cluster.yaml).
Platform Engineering reviews the request and owns the [team chart](../charts/teams-bootstrap/).
DevEx manages the [workload catalogue](bootstrap/workloads/staging-cluster.yaml)
on the spoke.

## What to look for in Harness

Platform uses **GitOps Reference Architecture → GitOps Admin → Applications**
(`gitops_reference/gitops_admin`). BU1 uses its own project
(`bu1/bu1gitopsadmin`) for the spoke catalogue.

| Harness project | Agent and Argo CD project | Application | What to review |
| --- | --- | --- | --- |
| `gitops_admin` | Hub · `platform-admin` | `spoke-staging-teams-bootstrap` | Team namespaces, deployers, AppProjects, mappings and the workload destination |
| `gitops_admin` | Hub · `platform-admin` | `spoke-staging-devex-bootstrap` | DevEx repository, spoke admin access and entry ApplicationSet |
| `bu1gitopsadmin` | Staging · `devex-admin` | `devex-staging-cluster` | The [DevEx workloads ApplicationSet](bootstrap/workloads-appset.yaml) |
| `bu1gitopsadmin` | Staging · `devex-admin` | `workloads-staging-cluster` | The Team A and Team B ApplicationSets |
| `team_a` | Staging · `team-a` | `team-a-staging-hello` | The Hello Deployment and Service in `team-a-staging` |

Keep hub sync permissions with Platform. Check [inherited access](../docs/architecture.md#platform-and-devex-access)
if a BU1-only user can manage either hub Application.

## Add an application

Add an entry to the team's `workloads` list in the [Staging catalogue](bootstrap/workloads/staging-cluster.yaml).
Team A's [Hello workload](apps/team-a/staging/) uses this entry.

```yaml
- name: hello
  namespace: team-a-staging
  path: devex-team/apps/team-a/staging
```

The [DevEx ApplicationSet](bootstrap/workloads-appset.yaml) selects the
catalogue using the registered cluster key. The [shared chart](../charts/application-sets/)
generates one ApplicationSet per team. Each generated Application uses the
team's AppProject and deploys through its namespace's service account.
Team B has an empty workload list, so it has no Application to sync.

| Team | Argo CD project | Harness project ID | Approved namespaces |
| --- | --- | --- | --- |
| Team A | `team-a` | `team_a` | `team-a-staging`, `team-a-test` |
| Team B | `team-b` | `team_b` | `team-b-staging`, `team-b-test` |

Preview the team ApplicationSets and Hello workload from the repository root.
For a fork, replace both `repoURL` and `revision` below with the values in the
[Staging spoke settings](../fleet-registration/spoke-bootstrap/workloads/spoke-staging/values.yaml).

```sh
helm template devex-workloads charts/application-sets \
  -f devex-team/bootstrap/workloads/staging-cluster.yaml \
  --set-string group=staging-cluster,revision=main \
  --set-string repoURL=https://github.com/harness-landing-zone/harness-gitops.git
kubectl kustomize devex-team/apps/team-a/staging
```

## Roll out Staging

1. Verify the hub's `hub-admin` mapping is Ready and both hub bootstrap Applications
   belong to `platform-admin`. Platform reviews and manually syncs Teams
   Bootstrap with pruning off. Confirm the four namespaces, team mappings
   and workload destination are ready.
2. Confirm the [configured DevEx project](../fleet-registration/spoke-bootstrap/workloads/spoke-staging/values.yaml)
   exists in BU1. Platform reviews and manually syncs DevEx Bootstrap with
   pruning off. Verify the spoke's `devex-admin` mapping is Ready.
3. On the Staging agent, an authorised operator reviews [workloads-appset.yaml](bootstrap/workloads-appset.yaml)
   and syncs `devex-staging-cluster` in the `devex-admin` AppProject,
   followed by `workloads-staging-cluster`. Verify both team ApplicationSets.
4. In BU1's Team A project, sync `team-a-staging-hello` if needed. Verify
   that the Deployment is Ready and the Service has a ready endpoint.

### Existing installations

For a hub previously mapped into BU1, follow the
[hub migration](../workshop/README.md#move-existing-bootstrap-applications-to-platform)
before rolling out changes. Keep both Application names and destinations intact.

For an upgrade from the standalone Hello Application, keep pruning off during
the handover. Verify the team AppProjects and mappings retain their identities,
then check that Hello retains its UID and gains the `team-a-staging`
ApplicationSet as its owner. Investigate any remaining prune candidates
before removing resources.
