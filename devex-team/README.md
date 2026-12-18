# DevEx Staging example

DevEx owns the AppProjects, Harness project mappings and Application in
[staging/](staging/). [apps/team-a/staging/](apps/team-a/staging/) holds the
sample workload. The two paths model separate repositories in the public
workshop. Platform owns the spoke bootstrap, repository registration,
namespace access and deployment identities.

| Team | Harness project in BU1 | Allowed namespace | Application |
| --- | --- | --- | --- |
| Team A | `team_a` | `team-a-staging` | `team-a-staging-hello` |
| Team B | `team_b` | `team-b-staging` | None in this example |

Preview the two entrypoints locally. Kustomize reads these files without
contacting Kubernetes.

```bash
kubectl kustomize devex-team/staging
kubectl kustomize devex-team/apps/team-a/staging
```

## Roll out Staging

After pushing, Platform checks that `spoke-staging-workload-destination` is
synced on the hub. Check the SecretStore and ExternalSecret named
`workload-destination` are Ready in the spoke’s `workload-agent` namespace.
Confirm that Staging reports exactly one healthy connection for
`https://kubernetes.default.svc.cluster.local`. Check that each deployer can
write a Deployment in its own namespace and is denied in the other team's
namespace. The shared destination account should be denied direct writes
and Secret reads in both namespaces.

The [spoke bootstrap](../fleet-registration/bootstrap/fleet-member-bootstrap.yaml)
creates `spoke-staging-devex-bootstrap` for opted-in Staging. It inherits
the hub’s `platform-admin` AppProject and its existing mapping to GitOps Admin.
The [team AppProjects and mappings](staging/) belong to the spoke.

The hub tracks `devex-team/staging` at the fleet revision. Because
`platform-admin` has fleet-wide permissions, Platform reviews the exact
commit and syncs it manually with pruning off. Check each team’s source
repository, namespace, deployer and Harness project ID, and confirm the
sample Application still uses manual sync. For a fork, update the team
repository allowlists and the sample Application’s source.

Once both Harness mappings are ready, manually sync
`team-a-staging-hello` on the spoke with prune off. Its source is
`devex-team/apps/team-a/staging` on `feat/ra-architecture`.
Check that the Deployment is ready and the Service has a ready endpoint
in `team-a-staging`. Team B has no sample Application.
