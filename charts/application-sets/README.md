# Fleet ApplicationSets

The chart defines each component once. A bootstrap Application chooses presets,
enables components and selects registered clusters. Each enabled component
generates one ApplicationSet on the Platform hub.

| Preset | Components |
|---|---|
| [addons](values/addons.yaml) | `external-secrets`, `hga-controller`, `platform-agent`, `devex-bootstrap-projects` |
| [agents](values/agents.yaml) | `harness-key`, `tenant-agent` |
| [tenancy](values/tenancy.yaml) | `agent-tenancy`, `devex-bootstrap`, `remote-destination` |
| [workload-access](values/workload-access.yaml) | `workload-access`, `workload-access-eso` |

## Select components

The [hub](../../bootstrap/cluster-addons.yaml) enables three components by default.
The [member bootstrap](../../fleet/bootstrap/fleet-member-bootstrap.yaml)
uses two sources per registered member. One selects spoke-hosted infrastructure.
The other manages approved workload access and optional remote registration.

```yaml
presets: [addons, agents]
globalSelectors:
  matchLabels: {fleet_member: spoke}
  matchExpressions:
    - {key: agent_placement, operator: NotIn, values: [hub]}
memberName: spoke-staging
external-secrets: {enabled: true}
harness-key: {enabled: true}
tenant-agent: {enabled: true}
```

Preview a selection locally from the repository root.

```bash
helm template review charts/application-sets --namespace hga-hub-agent \
  --set 'presets[0]=addons,globalSelectors.matchLabels.fleet_member=hub-cluster,external-secrets.enabled=true,platform-agent.enabled=true'
```

- Use a list of preset names. Loading a preset enables nothing by itself.
  Unknown components, duplicate definitions and quoted booleans fail rendering.
- Set `fleet_member` to `hub-cluster` or `spoke`. For spokes, `memberName`
  pins the generated selectors and prefixes the ApplicationSet names.
  Global and component selectors must both match. `selectorMatchLabels`
  adds constraints. Conflicting labels are rejected.
- Set a distinct `group` for additional callers. It prefixes ApplicationSet
  names and labels the generated Applications. Use disjoint cluster selections
  so two callers cannot own the same Application.
- `manualSync: true` disables automatic sync for a component. Required manual
  reviews cannot be switched off. Source paths, Helm values, projects and
  destinations are controlled by Platform in the reviewed presets.
- `setNames` preserves existing ApplicationSet names. `byFleet` holds the
  few differences in runtime policy, naming and scoped ESO configuration.

## Harness key

The `agents` preset groups the controller's registration key with the tenant
runtime. ESO retrieves the API key from a restricted store. Each registered
agent receives a separate runtime token. Keep both credentials out of Git.

- A spoke uses its [membership record](../../fleet/members/spoke-staging.yaml.example).
  The registered `tenant` and `harness_api_key_path` must agree.
- For a hub hosting tenant agents, list each approved organization once in
  [the hub bootstrap](../../bootstrap/cluster-addons.yaml). This example
  creates two key Applications regardless of the number of agents.

```yaml
harness-key:
  enabled: true
  tenants: [bu1, bu2]
```

The current workshop uses `ORG` credentials for tenant agents. Project-scoped
keys require separate provisioning and policy support. The Platform account
agent keeps its own Day 0 credential.

## Where configuration lives

[Agent records](../../fleet/agents/) choose identity, namespace and CRD
ownership. The runtime uses [shared defaults](../../fleet/agents/default.yaml).
[Tenancy records](../../fleet/tenancy/) define projects and namespace
grants. See [hub-hosted tenant agents](../../docs/architecture.md#hub-hosted-tenant-agents)
for a multi-destination example.

## Migration and offboarding

Version 0.4 replaces `catalog` and explicit `applicationSets` inputs with
`presets`. The old workload list renderer and source-index overrides have
been removed. Team delivery uses [reviewed ApplicationSets](../../devex-team/bootstrap/).
The `platform-agent` switch retains the `hub-agent` ApplicationSet and
`hub-cluster-agent` Application.
The `harness-key` switch retains the existing `org-key` resource names and
`harness-api-key-<tenant>` Secrets. Direct callers of the ESO chart use
`mode: harness-key` and `harnessKey.remoteKey`.

Update the chart, callers and Platform records in one published revision.
Turning a switch off excludes it from the render. Existing ApplicationSets
can still reconcile because pruning is disabled. Follow the
[migration notes](../../docs/architecture.md#migration) and
[offboarding procedure](../../workshop/README.md#teardown) before removing agents,
mappings or credentials.
