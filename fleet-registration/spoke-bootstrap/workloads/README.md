# Team onboarding

DevEx adds one entry to the [spoke values file](spoke-staging/values.yaml)
and opens a pull request. Platform Engineering verifies that the Harness
project belongs to the spoke's organisation and reviews the rendered access.

```yaml
teams:
  - name: team-a
    harnessProjectId: team_a
    namespaces:
      - team-a-staging
      - team-a-test
```

List every namespace the team needs on this spoke. Each name must start with
the team name followed by a hyphen and appear only once. Both namespaces
above run on Staging. The spoke environment supplies the namespace label.

The [team chart](../../../charts/teams-bootstrap/) creates one AppProject
and one Harness project mapping per team. Each namespace gets its own
deployer. For example, Team A can deploy a Service to `team-a-test` only
through `team-a-test-deployer`. The AppProject permits Deployments and Services.
The spoke controller maps the AppProject to `team_a` in Harness.

The spoke bootstrap loads `team-access` from the [spoke catalogue](../values.yaml)
at the configured fleet Git revision. The ApplicationSet requires a registered spoke with tenant and
environment labels, `enable_agents: "true"`, `enable_workload_access: "true"`,
and a matching `<spoke>/values.yaml` containing the approved teams.
Staging is opted in. Prod has a member example and no team list.
The workshop uses the spoke name as the agent resource name.

`<spoke>-team-access` uses `teams-bootstrap` to create the listed
namespaces, enforce restricted Pod Security, and bind a separate
ServiceAccount, Role and RoleBinding named `<namespace>-deployer` in each
namespace, such as `team-a-staging-deployer`. Each account can
write approved workload kinds only in its own namespace. The namespaced
roles grant no Secret access, impersonation, RBAC writes or cluster
resources.

`<spoke>-repository` registers the public workshop Git URL with spoke
Argo CD as `workload-agent/devex-repository`. It inherits the URL from the
registered spoke, including a public workshop fork. The Secret holds only
the Git type and URL. The default AppProject continues to deny sources and
destinations.

## Staging workload destination

`enable_workload_destination: "true"` adds `spoke-staging-workload-destination`
using the same team list as Team Access. The spoke gets one explicit
`workload-agent/workload-destination` Argo CD cluster Secret for
`https://kubernetes.default.svc.cluster.local`, with TLS verification and
cluster-scoped resources disabled. The implicit destination stays disabled.

The destination account can read the sample's workload and health resources in
the listed namespaces. It has no direct workload writes, Secret access or RBAC
writes. Each namespace grants impersonation of its own deployer by name. Staging
requires a matching AppProject deployer for every sync. The destination account
is trusted to impersonate all four deployers, so Platform must review and protect
the exact project, destination and deployer bindings before syncing control
manifests. Keep both Secrets and the ESO configuration under Platform control.

For this POC, Kubernetes populates the long-lived service account Secret
`workload-destination-token` in `workload-agent`. The token has no scheduled
expiry. Git contains only the Secret declaration. Platform owns rotation and
revocation outside this workshop.

A namespace-scoped [ESO controller](../external-secrets/workload-values.yaml)
reuses the spoke's CRDs and webhook. Its Kubernetes SecretStore reads the
token and CA through a dedicated reader. The `workload-destination`
ExternalSecret checks the source every minute and updates the Argo CD
cluster Secret when Platform replaces the source. ESO does not rotate the token.

Removing an opt-in or team values file stops new Team Access generation.
The fleet's create-update policy preserves existing Applications. To revoke
workload access, remove the affected RoleBindings after stopping reconciliation.
To remove the destination, stop reconciliation, delete its ExternalSecret and
revoke the credential by deleting the source token Secret.
Team namespaces are retained. The Staging rollout sequence is in the
[DevEx example](../../../devex-team/README.md).
