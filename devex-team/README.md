# DevEx on Staging

DevEx proposes team access in the [Staging team list](bootstrap/teams-bootstrap/staging-cluster.yaml).
Platform Engineering reviews the request and owns the [team chart](../charts/teams-bootstrap/).
DevEx manages the [workload catalogue](bootstrap/workloads/staging-cluster.yaml)
on the spoke.

## What to look for in Harness

Open **Business Unit 1 → GitOps Admin → Applications**. The agent identifies
which cluster reconciles each Application.

| Agent | Argo CD project | Application | What to review |
| --- | --- | --- | --- |
| Hub | `bu1-admin` | `spoke-staging-teams-bootstrap` | Team namespaces, deployer permissions, AppProjects, mappings and the workload destination |
| Hub | `bu1-admin` | `spoke-staging-devex-bootstrap` | DevEx repository, spoke admin access and entry ApplicationSet |
| Staging | `devex-admin` | `devex-staging-cluster` | The [DevEx workloads ApplicationSet](bootstrap/workloads-appset.yaml) |
| Staging | `devex-admin` | `workloads-staging-cluster` | The Team A and Team B ApplicationSets |

The two hub Applications use the [BU1 hub mapping](../addons/control-plane/hub-cluster/gitops-agents-config/account-agent/values.yaml).
Viewing them requires access to BU1 GitOps Admin. The mapping alone grants
no user permissions. Use a viewer-only account to check resource-tree access.
Project Admin includes edit, sync and delete permissions. Check inherited
roles at the organisation and account levels as well.

**Shared access in the workshop.** Both hub `bu1-admin` and spoke
`devex-admin` map to `bu1gitopsadmin`. A project-wide sync grant can reach
both agents. Keep hub bootstrap syncs and the cluster-admin connection with
Platform. For separate administration, split the Harness projects and role
assignments as described in [Platform and DevEx access](../docs/architecture.md#platform-and-devex-access).

## Add an application

Add an entry to the team's `workloads` list in the [Staging catalogue](bootstrap/workloads/staging-cluster.yaml).
Team A's [Hello workload](apps/team-a/staging/) uses this entry.

```yaml
- name: hello
  namespace: team-a-staging
  path: devex-team/apps/team-a/staging
```

The [shared chart](../charts/application-sets/) generates one ApplicationSet
per team. Each generated Application uses the team's AppProject and deploys
through its namespace's service account. Team B has an empty workload list.
The legacy [staging directory](staging/) declares the same ApplicationSet
names. The current bootstrap does not load it. Leave it out of the rollout.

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
  --set-string group=staging-cluster,revision=feat/ra-architecture \
  --set-string repoURL=https://github.com/harness-landing-zone/harness-gitops.git
kubectl kustomize devex-team/apps/team-a/staging
```

## Roll out Staging

1. Verify the BU1 mapping is Ready and both hub Applications belong to
   `bu1-admin`. Platform reviews and manually syncs Teams Bootstrap with
   pruning off. Confirm the four namespaces, team mappings and workload
   destination are ready.
2. Platform reviews and manually syncs DevEx Bootstrap with pruning off.
3. On the Staging agent, an authorised operator reviews [workloads-appset.yaml](bootstrap/workloads-appset.yaml)
   and syncs `devex-staging-cluster` in the `devex-admin` AppProject,
   followed by `workloads-staging-cluster`. Verify both team ApplicationSets.
4. In BU1's Team A project, sync `team-a-staging-hello` if needed. Verify
   that the Deployment is Ready and the Service has a ready endpoint.

### Existing installations

When moving the two hub Applications from `platform-admin`, keep their names
and destinations unchanged. Check their new project and resource trees
before syncing. Changing the project alone requires no workload redeployment.

For an upgrade from the standalone Hello Application, keep pruning off during
the handover. Verify the team AppProjects and mappings retain their identities,
then check that Hello retains its UID and gains the `team-a-staging`
ApplicationSet as its owner. Investigate any remaining prune candidates
before removing resources.
