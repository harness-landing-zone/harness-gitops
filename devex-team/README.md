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

The hub creates `spoke-staging-devex-bootstrap` only for opted-in Staging.
It tracks `devex-team/staging` at the registered fleet revision and uses
[a dedicated hub AppProject](../bootstrap/devex-bootstrap-project.yaml)
that allows only AppProjects, Applications and Harness project mappings in
`workload-agent` on Staging, using the exact public workshop repository.
A fork needs a reviewed change to the repository allowlists and sample source.

The hub Application has no automated sync or prune. The kind allowlist
does not validate fields inside a control manifest. Keep write access to the
hub Application and the spoke's control resources with Platform. Review the
exact Git commit, including each project's namespace and deployer, the
mapping IDs, and the sample Application's source and manual sync policy.
Then manually sync that reviewed commit on the hub with prune off.

Once both Harness mappings are ready, manually sync
`team-a-staging-hello` on the spoke with prune off. Its source is
`devex-team/apps/team-a/staging` on `feat/ra-architecture`.
Check that the Deployment is ready and the Service has a ready endpoint
in `team-a-staging`. Team B has no sample Application.
