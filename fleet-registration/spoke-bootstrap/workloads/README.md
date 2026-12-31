# Team onboarding

DevEx adds one entry to the [Staging team list](../../../devex-team/bootstrap/teams-bootstrap/staging-cluster.yaml)
and opens a pull request. Platform Engineering verifies that the Harness
project belongs to the spoke's organisation and reviews the target cluster,
namespaces and rendered permissions. Both Applications run on the hub
under [`platform-admin`](../../../charts/hub-bootstrap/templates/root-appset.yaml),
which allows all destinations. They sync automatically, so review the
namespace list before merging.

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

## Two hub Applications

Both [catalogue entries](../values.yaml) require a registered spoke with
`tenant` and `environment` labels and a matching [spoke values file](spoke-staging/values.yaml)
at the fleet revision. The file selects a DevEx repository, revision, path
and cluster key. Teams Bootstrap reads `teams-bootstrap/<clusterKey>.yaml`
under that path. The workshop uses the spoke name as the agent resource name.

Set `enable_agents`, `enable_external_secrets`, `enable_workload_access` and
`enable_workload_destination` to `"true"` for Teams Bootstrap. DevEx Bootstrap
also requires `enable_devex_bootstrap: "true"`. Staging enables all five.
The optional Prod member lacks the destination and DevEx flags and has no
matching spoke values file, so its example team list stays unused.

**`<spoke>-teams-bootstrap` grants team access.** It creates the workload destination
and uses `teams-bootstrap` to create the listed
namespaces, enforce restricted Pod Security, and bind a separate
ServiceAccount, Role and RoleBinding named `<namespace>-deployer` in each
namespace, such as `team-a-staging-deployer`. Each account can
write approved workload kinds only in its own namespace. The namespaced
roles grant no Secret access, impersonation, RBAC writes or cluster
resources.

**`<spoke>-devex-bootstrap` connects DevEx.** It retries until the workload
destination exists. It registers `devex.repository.url` with spoke Argo CD in the
`workload-agent/devex-repository` Secret and installs the DevEx project,
mapping, access rules and entry ApplicationSet. The Secret holds only the
Git type and URL. The default AppProject continues to deny sources and destinations.

## Staging workload destination

Teams Bootstrap uses the same team list for the deployers and the destination.
The spoke gets one explicit
`workload-agent/workload-destination` Argo CD cluster Secret for
`https://kubernetes.default.svc.cluster.local`. Argo CD verifies TLS and
disables cluster-scoped resources. The implicit destination stays disabled.

The destination account can read the sample's workload and health resources in
the listed namespaces. It has no direct workload writes, Secret access or RBAC
writes. Each namespace grants impersonation of its own deployer by name. Staging
requires a matching AppProject service account for every sync. With DevEx
enabled, the connection also includes `workload-agent`. The [DevEx bindings](../../../charts/devex-bootstrap/templates/access.yaml)
let the destination read ApplicationSets and impersonate `devex-appsets`
there, in addition to the four team deployers. That identity can create,
update and patch ApplicationSets. Platform reviews the project and deployer
bindings and controls both Secrets and the ESO configuration.

For this POC, Kubernetes populates the long-lived service account Secret
`workload-destination-token` in `workload-agent`. The token has no scheduled
expiry. Git contains only the Secret declaration. Platform owns rotation and
revocation outside this workshop.

A namespace-scoped [ESO controller](../external-secrets/workload-values.yaml)
reuses the spoke's CRDs and webhook. Its Kubernetes SecretStore reads the
token and CA through a dedicated reader. The `workload-destination`
ExternalSecret checks the source every minute and updates the Argo CD
cluster Secret when Platform replaces the source. ESO does not rotate the token.

Removing a required label or the spoke values file stops new Application
generation. Removing only the DevEx team list can cause a render error.
The fleet's create-update policy preserves existing Applications. To revoke
workload access, remove the affected RoleBindings after stopping reconciliation.
To remove the destination, stop reconciliation, delete its ExternalSecret and
revoke the credential by deleting the source token Secret.
Team namespaces are retained. The Staging rollout sequence is in the
[DevEx example](../../../devex-team/README.md).
