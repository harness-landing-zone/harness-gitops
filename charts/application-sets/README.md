# ApplicationSets

The platform team uses this Helm chart to decide which components each
cluster receives. A catalogue lists the components and the cluster labels
that select them. For example, the hub can install OpenBao for the fleet
while each spoke gets its own GitOps agent.

Helm renders one **ApplicationSet** on the hub for each enabled catalogue
entry. The Argo CD ApplicationSet controller then creates **Applications**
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

This example shows the repository registration for Staging. It combines
the bootstrap settings with a simplified entry from the spoke catalogue.

```yaml
group: spoke-staging
namePrefix: spoke-staging-
project: platform-admin
applicationSets:
  repository:
    name: '{{ .name }}-repository'
    selector:
      matchLabels:
        name: spoke-staging
        fleet_member: spoke
        enable_agents: "true"
        enable_workload_access: "true"
      matchExpressions:
        - key: tenant
          operator: Exists
    destination:
      namespace: workload-agent
    sources:
      - path: charts/fleet-secret
        helm:
          releaseName: spoke-repository
          valuesObject:
            mode: repository
            repository:
              url: '{{ .metadata.annotations.repo_url }}'
```

1. **Name the ApplicationSet.** Helm loops over `.Values.applicationSets`.
   It combines `namePrefix` with the entry key `repository` to produce
   `spoke-staging-repository`. The required `group` label ties related
   ApplicationSets and Applications together.
2. **Select the cluster.** Argo CD compares `selector` with the labels on
   each registered cluster Secret. Staging must match every condition,
   including the presence of a tenant label.
3. **Resolve the Application.** Helm leaves expressions such as `{{ .name }}`
   intact. Argo CD replaces them with the matched cluster’s details. Here
   the Application name also resolves to `spoke-staging-repository`.
4. **Register the repository.** Argo CD uses the cluster’s repository URL
   to render [Fleet Secret](../fleet-secret/README.md) in `repository` mode.
   The resulting Secret registers the public Git repository with Argo CD
   on the spoke.

## When a component needs a Git file

A selector alone generates one Application per matching cluster. Adding
`gitFiles` combines the cluster and Git generators in a matrix. Each matching
file produces an Application for that cluster.

For example, `team-access` looks for
`fleet-registration/spoke-bootstrap/workloads/{{ .name }}/values.yaml`.
For Staging, the [matching file](../../fleet-registration/spoke-bootstrap/workloads/spoke-staging/values.yaml)
lists the teams, their Harness project IDs and their approved namespaces.
If the ApplicationSet exists but no Application appears, check both the
cluster labels and the file at the configured Git revision.

## Sources and sync behaviour

- **Sources.** Use `path` and `releaseName` for a chart in Git, or
  `chartName`, `chartRepository` and `defaultVersion` for a published chart.
  Use `sources` for explicit Argo CD sources, as in the example. Helm rejects
  entries that combine `sources` with either shorthand.
- **Sync.** By default, Argo CD syncs changes automatically and corrects drift.
  Pruning is disabled. [Team Access](../../fleet-registration/spoke-bootstrap/workloads/README.md)
  and the [DevEx bootstrap](../../devex-team/README.md) use `manualSync: true`
  so Platform can review the manifests before syncing.
- **Removal.** The default `create-update` policy keeps existing Applications
  when a cluster stops matching. Removing a label or file does not offboard
  a spoke. Follow the [workshop teardown](../../workshop/README.md#teardown).
