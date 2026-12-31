# Developer Experience (DevEx) on Staging

DevEx proposes team access in the [Staging team list](bootstrap/teams-bootstrap/staging-cluster.yaml).
Platform Engineering reviews the request and owns the [team chart](../charts/teams-bootstrap/).
DevEx manages the [workload catalogue](bootstrap/workloads/staging-cluster.yaml)
on the spoke.

## What to look for in Harness

Platform uses **GitOps Reference Architecture → GitOps Admin → Applications**
(`gitops_reference/gitops_admin`). BU1 uses its own project
(`bu1/bu1gitopsadmin`) for the spoke catalogue. [Stage 1](../workshop/1-harness-setup/README.md)
creates this project alongside Team A and Team B by default.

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
Team B has an empty workload list, so it has no Application.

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

Registering Staging starts this rollout. Every Application syncs automatically.

1. On the hub, `spoke-staging-teams-bootstrap` creates the four team namespaces,
   their deployers, the team mappings and the workload destination.
   `spoke-staging-devex-bootstrap` adds the `devex-admin` mapping and the
   entry ApplicationSet.
2. On Staging, `devex-staging-cluster` installs [workloads-appset.yaml](bootstrap/workloads-appset.yaml).
   It generates `workloads-staging-cluster`, which creates both team ApplicationSets.
3. `team-a-staging-hello` deploys Hello in `team-a-staging`.

Each Application retries until the resources it needs exist. Sync errors are
normal at first and can take several minutes to clear. Check the result, and
repeat a command if its resource has not appeared yet.

```bash
hub=k3d-hga-hub
context=k3d-hga-spoke-staging
kubectl --context "$hub" -n hga-hub-agent get applications \
  spoke-staging-teams-bootstrap spoke-staging-devex-bootstrap
kubectl --context "$context" get namespaces -l environment=staging
kubectl --context "$context" -n workload-agent get \
  harnessgitopsprojectmappings.gitops.harness.io
kubectl --context "$context" -n workload-agent get applications,applicationsets
kubectl --context "$context" -n team-a-staging rollout status deployment/hello --timeout=5m
kubectl --context "$context" get --raw \
  /api/v1/namespaces/team-a-staging/services/hello:8080/proxy/
```

Expect the two hub Applications and three Staging Applications to be Synced
and Healthy. The `team-a`, `team-b` and `devex-admin` mappings should be Ready.
The last command returns `Hello from Team A on Staging.`

## Approve changes in Git

A merged change to the team list, catalogue or workload manifests deploys
without another approval. Protect these paths and require review. To hold a
team's workloads for a manual sync, set `manualSync: true` on its entry in the
[Staging catalogue](bootstrap/workloads/staging-cluster.yaml). The team can
then sync the Application from its Harness project.
