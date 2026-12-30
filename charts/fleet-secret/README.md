# Fleet Secret

The platform team uses this Helm chart to connect the hub to each spoke
and configure application delivery on the spoke. The hub uses its own
credentials to install shared services. The spoke uses a separate service
account to deploy workloads to approved team namespaces.

## When to use each mode

Each Helm release selects one `mode`. The [fleet registration](../../fleet-registration/bootstrap/fleet-members.yaml)
and [spoke bootstrap](../../fleet-registration/spoke-bootstrap/values.yaml)
use separate releases to configure the same spoke.

| Mode | Where it runs | When to use it |
| --- | --- | --- |
| [`remote`](templates/remote-cluster-secret.yaml) (default) | Hub cluster | Register a spoke with Argo CD on the hub so the platform team can install and manage shared services there. |
| [`harness-key`](templates/harness-key.yaml) | Spoke cluster | Give the local controller permission to register the spoke’s GitOps agent in a specific Harness organisation. |
| [`repository`](templates/repository.yaml) | Spoke cluster | Register the public workshop repository or a public fork so Argo CD can read application manifests without Git credentials. |
| [`workload-destination`](templates/workload-destination.yaml) | Spoke cluster | Let Argo CD deploy to approved namespaces on the same cluster using each team’s designated service account. |

## How Helm selects a template

[Chart.yaml](Chart.yaml) identifies the chart and its version.
[values.yaml](values.yaml) supplies the defaults. Each release overrides
them with values from the fleet configuration. Follow a mode link above
to see its template.

The [workload destination template](templates/workload-destination.yaml)
starts with two Helm expressions.

```gotemplate
{{- if eq .Values.mode "workload-destination" }}
{{- include "fleet-secret.validateCommon" . }}
```

- `if eq` checks the release’s `mode`. Helm produces resources from this
  template only when the value is `workload-destination`.
- `include` calls a named helper in [\_helpers.tpl](templates/_helpers.tpl).
  The final `.` passes the current chart context, including the release values.

`fleet-secret.validateCommon` checks that `cluster.name` is a valid DNS
label of up to 40 characters and rejects the reserved names `hub-cluster`
and `in-cluster`. It also checks the format of `tenant` and `environment`
when supplied. The `remote`, `harness-key` and `workload-destination` templates
share these checks. The `repository` template validates its Git URL separately.

The other helper, `fleet-secret.labels`, adds chart and release information
to the hub’s ExternalSecret so operators can identify which release created it.

## How the Harness key works

Platform supplies two stores. In k3d the [workshop](../../workshop/2-clusters/openbao.tf)
creates both after External Secrets Operator (ESO) is ready. For another
backend, provide the same records through separately authorized stores.

| Mode | Default store | Record |
|---|---|---|
| `remote` | `ClusterSecretStore/fleet-secrets` restricted to `hga-hub-agent` | `remoteKey` points to `clusters/<spoke>` with `server`, `caData` and `token` |
| `harness-key` | `SecretStore/hga-harness-key-<tenant>` in `hga-system` on the spoke | `harnessKey.remoteKey` must match `orgs/<tenant>/harness` with property `api_key` |

Set `secretStore` and `secretStoreKind` for fleet connections, or
`harnessKey.secretStore` and `harnessKey.secretStoreKind` for the controller
key. Each of these modes renders only an ExternalSecret. Keep provider
authentication, policies and TLS configuration with the store owner.

The [spoke catalogue](../../fleet-registration/spoke-bootstrap/values.yaml)
reads `tenant` and `harness_api_key_path` from the registered cluster. In the
workshop, ESO writes `hga-system/harness-api-key-bu1` for the controller.
This key still has BU1 organisation scope. The agent connects to Harness
with its own token. The account-level key stays on the hub.

## How a workload destination is built

In the [Staging example](../../fleet-registration/spoke-bootstrap/workloads/README.md),
Teams Bootstrap supplies the mode, cluster name and environment. It loads the
[team list](../../devex-team/bootstrap/teams-bootstrap/staging-cluster.yaml)
for both this release and the team chart. The [spoke settings](../../fleet-registration/spoke-bootstrap/workloads/spoke-staging/values.yaml)
select the DevEx source. This excerpt shows the team inputs.

```yaml
mode: workload-destination
cluster:
  name: spoke-staging
environment: staging
teams:
  - name: team-a
    harnessProjectId: team_a
    namespaces:
      - team-a-staging
      - team-a-test
  - name: team-b
    harnessProjectId: team_b
    namespaces:
      - team-b-staging
      - team-b-test
```

1. **Validate the destination.** `.Release.Namespace` is where Helm installs
   the resources for Argo CD. This template requires `workload-agent`.
   Helm combines the explicit namespace lists into one connection for the
   spoke. It rejects empty lists, duplicates and names outside the team
   prefix. Only the team chart uses the Harness project IDs.
2. **Create the connection identity.** Kubernetes fills the destination
   service account’s token Secret with a token and the cluster CA certificate.
   The chart declares the Secret without storing credentials in Git.
3. **Register the cluster.** The `SecretStore` tells ESO how to read that
   Secret using a dedicated reader. The `ExternalSecret` tells ESO how to
   build the Argo CD cluster Secret. It points to the Kubernetes API of the
   cluster where Argo CD runs. With `devexEnabled: true`, the connection
   includes `workload-agent` alongside the four team namespaces.
4. **Grant team access.** The `range` loop creates a `Role` and `RoleBinding`
   in each team namespace. They let Argo CD read workload status and impersonate
   that team’s deployer. The [teams-bootstrap chart](../teams-bootstrap/)
   creates the namespaces and deployer accounts.
5. **Grant DevEx access separately.** The [DevEx Bootstrap bindings](../devex-bootstrap/templates/access.yaml)
   let the destination read ApplicationSets in `workload-agent` and impersonate
   `devex-appsets` to create, update and patch them.

The workshop token has no scheduled expiry. The platform team owns rotation
and revocation. ESO checks the source every minute by default
(`refreshInterval`) and updates the Argo CD Secret when the source changes.
