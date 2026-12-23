# ApplicationSets

The platform team uses this Helm chart to decide which components each
cluster receives. A catalogue lists the components and the cluster labels
that select them. For example, the hub can install OpenBao for the fleet
while each spoke gets its own GitOps agent.

Helm renders one **ApplicationSet** per enabled catalogue entry. Fleet
catalogues run on the hub. The [DevEx workload catalogue](../../devex-team/bootstrap/workloads/staging-cluster.yaml)
runs on the spoke. The Argo CD ApplicationSet controller creates **Applications**
for the matching clusters. Each Application tells Argo CD what to deploy
and where.

## Where the configuration lives

| File | What it controls |
| --- | --- |
| [Chart defaults](values.yaml) | Shared settings for naming, Git sources, projects and sync policies. |
| [Hub add-ons](../../addons/bootstrap/addons.yaml) | Selects the hub for External Secrets, OpenBao, agent upgrades and [per-agent project configuration](../gitops-agents-config/README.md). |
| [Spoke catalogue](../../fleet-registration/spoke-bootstrap/values.yaml) | Which controllers, agents, credentials and workload permissions each spoke receives. |
| [Spoke bootstrap](../../fleet-registration/bootstrap/fleet-member-bootstrap.yaml) | Supplies the spoke name, Git revision and project, and restricts each selector to its own spoke. |
| [Helm template](templates/application-sets.yaml) | Converts each enabled entry into an ApplicationSet with a generator and an Application template. |

## How to read a catalogue entry

This excerpt combines Staging's bootstrap settings with the repository
source of `devex-bootstrap`. The full catalogue also loads the spoke values
and installs the DevEx chart.

```yaml
group: spoke-staging
namePrefix: spoke-staging-
project: platform-admin
applicationSets:
  devex-bootstrap:
    name: '{{ .name }}-devex-bootstrap'
    project: bu1-admin
    manualSync: true
    gitFiles: 'fleet-registration/spoke-bootstrap/workloads/{{ .name }}/values.yaml'
    selector:
      matchLabels:
        name: spoke-staging
        fleet_member: spoke
        enable_agents: "true"
        enable_workload_access: "true"
        enable_workload_destination: "true"
        enable_external_secrets: "true"
        enable_devex_bootstrap: "true"
      matchExpressions:
        - key: tenant
          operator: Exists
        - key: environment
          operator: Exists
    destination:
      namespace: workload-agent
    sources:
      - path: charts/fleet-secret
        helm:
          releaseName: spoke-repository
          parameters:
            - name: mode
              value: repository
            - name: repository.url
              value: '{{ .devex.repository.url }}'
              forceString: true
```

1. **Name the ApplicationSet.** Helm loops over `.Values.applicationSets`.
   It combines `namePrefix` with the entry key `devex-bootstrap` to produce
   `spoke-staging-devex-bootstrap`. The required `group` label ties related
   ApplicationSets and Applications together.
2. **Select the cluster.** Argo CD compares `selector` with the labels on
   each registered cluster Secret. Staging must match every condition,
   including the tenant and environment labels.
3. **Resolve the Application.** Helm leaves expressions such as `{{ .name }}`
   intact. Argo CD combines the cluster details with the matching Git file
   to generate `spoke-staging-devex-bootstrap` under `bu1-admin`.
4. **Register the repository.** Platform syncs Teams Bootstrap first, then
   DevEx Bootstrap. [Fleet Secret](../fleet-secret/README.md) registers
   `devex.repository.url` on the spoke. The cluster's `repo_url` annotation
   supplies the platform chart source.

## When a component needs a Git file

For fleet entries, a selector alone generates one Application per matching cluster. Adding
`gitFiles` combines the cluster and Git generators in a matrix. Each matching
file produces an Application for that cluster.

Both `teams-bootstrap` and `devex-bootstrap` look for
`fleet-registration/spoke-bootstrap/workloads/{{ .name }}/values.yaml`.
For Staging, the [matching file](../../fleet-registration/spoke-bootstrap/workloads/spoke-staging/values.yaml)
selects the DevEx repository, revision, path and cluster key. Teams Bootstrap
reads the [team list](../../devex-team/bootstrap/teams-bootstrap/staging-cluster.yaml)
from that source.
If the ApplicationSet exists but no Application appears, check both the
cluster labels and the file at the configured Git revision.

## Sources and sync behaviour

- **Sources.** Use `path` and `releaseName` for a chart in Git, or
  `chartName`, `chartRepository` and `defaultVersion` for a published chart.
  Use `sources` for explicit Argo CD sources, as in the example. Helm rejects
  entries that combine `sources` with either shorthand.
- **Sync.** By default, fleet Applications sync automatically and correct drift.
  Pruning is disabled. [Teams Bootstrap](../../fleet-registration/spoke-bootstrap/workloads/README.md)
  and [DevEx Bootstrap](../../devex-team/README.md) use `manualSync: true`
  so Platform can review the manifests before syncing. Team workloads
  default to manual sync on the spoke.
- **Removal.** The default `create-update` policy keeps existing Applications
  when a cluster stops matching. Removing a label or file does not offboard
  a spoke. Follow the [workshop teardown](../../workshop/README.md#teardown).
