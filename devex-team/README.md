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

For a later install, the reviewed control path is `devex-team/staging`
in the spoke's `workload-agent` namespace. The Application points to the
public workshop repository on `feat/ra-architecture` and syncs manually.
There is no root Application in this example.

The proposed destination is one explicit registration for
`https://kubernetes.default.svc.cluster.local`. Before enabling delivery,
Platform must verify TLS and connect Team A syncs to
`team-a-staging-deployer` in `team-a-staging`. An AppProject limits what Argo
CD accepts. Kubernetes RBAC determines which identity performs the write.
The existing spoke has no write destination configured. Platform must
independently review DevEx control manifests and enforce the approved
project, source path, destination and identity before automating delivery.

For the first live test after those prerequisites are met, verify both
Harness mappings, then manually sync Team A with prune off. Check that the
`hello` Deployment is ready and the Service has a ready endpoint in
`team-a-staging`. Verify separately that the Team A deployment identity
cannot write workloads in `team-b-staging`.
