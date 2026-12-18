# DevEx on Staging

DevEx requests team access through a pull request to the
[Staging team list](../fleet-registration/spoke-bootstrap/workloads/spoke-staging/values.yaml).
Platform Engineering reviews the request and uses the
[team chart](../charts/teams-bootstrap/) to create one AppProject and Harness
mapping per team and a dedicated deployer in each namespace. DevEx maintains the ApplicationSets
in [staging/](staging/). The hub installs them on the spoke after review.

| ApplicationSet | Argo CD project | BU1 project | Approved namespaces | Generated Application |
| --- | --- | --- | --- | --- |
| [Team A](staging/team-a.yaml) | `team-a` | `team_a` | `team-a-staging`, `team-a-test` | `team-a-staging-hello` |
| [Team B](staging/team-b.yaml) | `team-b` | `team_b` | `team-b-staging`, `team-b-test` | None until the first entry |

## Add an application

Add a unique name, an approved namespace and a workload directory to the team's `list.elements`.
Team A's example uses the [Hello workload](apps/team-a/staging/).

```yaml
- name: hello
  namespace: team-a-staging
  path: devex-team/apps/team-a/staging
```

The spoke ApplicationSet controller generates one Application per entry.
Each template fixes the team project. Its AppProject limits deployments to
the team's approved namespaces. Adding a namespace alone creates no workload.
For a fork, update the source URL and revision in both templates to match
the registered repository.

Preview the two ApplicationSets and the example workload locally.

```sh
kubectl kustomize devex-team/staging
kubectl kustomize devex-team/apps/team-a/staging
```

## Roll out Staging

1. On the hub, review and manually sync `spoke-staging-team-access` with
   pruning off. Confirm all four namespaces are Active, both mappings are
   Ready on the spoke and the
   [workload destination](../fleet-registration/spoke-bootstrap/workloads/README.md)
   is synced. The destination syncs automatically and may retry while new
   namespaces are pending. Check that each deployer can write only in its own namespace.
2. Review and manually sync `spoke-staging-devex-bootstrap` on the hub with
   pruning off. Its resource tree should show two ApplicationSets. Check
   their status in the spoke's `workload-agent` namespace.
3. In BU1's Team A project, manually sync `team-a-staging-hello` if needed.
   Check that the Deployment is Ready and the Service has a ready endpoint.
   Team B has no sample workload.

### Upgrading from the standalone Application

Wait until both hub Applications show the new revision and manual sync.
Keep pruning off throughout the handover. Sync Team Access first so that
it takes over the existing AppProjects and mappings in place. Check their
identities and mapping readiness before syncing the DevEx bootstrap.
Verify that the existing Hello Application keeps its UID and gains
`team-a-staging` as its ApplicationSet owner. If the old hub Application
still lists a resource for pruning, check its tracking label before cleanup.
Do not prune a live team mapping or the Hello Application during this move.
