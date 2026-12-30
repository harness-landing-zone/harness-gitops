# Harness GitOps reference architecture

OpenTofu creates the account agent and the root ApplicationSet. The root
Application reads [bootstrap/](../bootstrap/). Its two children install hub
add-ons and the fleet registration ApplicationSets under Platform control.

[Registration diagram](diagrams/platform.svg) · [Workshop](../workshop/README.md)

## Hub and fleet

The [hub bootstrap](../bootstrap/cluster-addons.yaml) selects the
[shared presets](../charts/application-sets/README.md) and
enables ESO, the manual account agent upgrade and the manual DevEx bootstrap
project. The existing agent and token keep their release identities.

[Fleet Members](../fleet/bootstrap/fleet-members.yaml) discovers
only files ending in `.yaml` in the [member directory](../fleet/members/).
Both examples end in `.yaml.example`. A cluster workspace alone cannot grant
membership. After approval, ESO creates the Platform connection on the hub.

[Member bootstrap](../fleet/bootstrap/fleet-member-bootstrap.yaml)
renders two Helm sources on the hub, each pinned to a registered cluster. The
member name prefixes the generated ApplicationSets to avoid collisions.

| Placement | Agent and tenancy | Workload cluster |
|---|---|---|
| `spoke` (default) | Restricted runtime and team projects on the spoke | Controller, scoped ESO, optional workload access and local destination |
| `hub` | The same tenant runtime and team projects on the hub | Only approved namespaces, deployers and a scoped destination identity |

Both placements use [tenant-agent](../charts/application-sets/values/agents.yaml).
A host record is stored under `fleet/agents/<host>/`. The spoke
[Staging agent](../fleet/agents/spoke-staging/agent-staging.yaml)
installs its own Argo CD CRDs. Hub tenants share the Platform CRDs.
The [Harness key](../charts/application-sets/README.md#harness-key) is selected
once per host and tenant. Spokes read their approved membership. The hub
uses an explicit list of organizations.

The host owns the agent runtime and tenancy. The workload cluster owns
its namespace grants and deployers. Each agent has one tenancy record at
`fleet/tenancy/<host>/<agent>.yaml`. Its `workloads` map supplies
both the project destinations and each cluster's scoped grants. A spoke's
registered tenant must agree with the selected Git records.

## Hub-hosted tenant agents

This optional pattern has been exercised with synthetic records offline.
The workshop starts with only the Platform account agent. Keep the
spoke-hosted defaults unless you are deliberately testing remote delivery.

1. In [hub bootstrap values](../hub/bootstrap.yaml), enable `enable_agents`,
   `enable_workload_access` and, for team delivery, `enable_devex_bootstrap`.
   These labels belong to the OpenTofu-managed hub registration.
   In the [hub ApplicationSet](../bootstrap/cluster-addons.yaml), enable
   `harness-key`, `tenant-agent`, `agent-tenancy` and optionally `devex-bootstrap`.
   Set `harness-key.tenants` to `[bu1]` for this example.
2. Use a dedicated agent namespace and an unambiguous agent identifier.
   The example below belongs in `fleet/agents/hub-cluster/bu1-agent.yaml`.
3. Create `fleet/tenancy/hub-cluster/bu1-agent.yaml` based on the
   [Staging record](../fleet/tenancy/spoke-staging/spoke-staging.yaml).
   Set `agent.name` and `agentNamespace` to `bu1-agent`. Use each registered
   spoke's exact HTTPS server. Keep one namespace list per team and spoke.
   Authorize the hub and agent namespace explicitly in the
   [bootstrap project](../fleet/bootstrap-projects/bu1.yaml).
4. For each approved thin spoke, set `agent_placement: hub` in the physical
   workspace and the registration labels. Set `tenant: bu1` in the member
   record. Use the labels below. The member selects workload access on the
   spoke and the credential in the agent namespace on the hub.
5. Supply a restricted organization store in `hga-system` and a separate
   destination store in the agent namespace for each spoke. The workshop
   [helper](../workshop/2-clusters/k3d-openbao.sh) exposes `hub-org-store`,
   `hub-dest-store` and `register-destination`. These are separate from
   normal hub provisioning. Publish only the scoped delivery identity after
   workload access is ready. Never reuse the Platform registration token.
6. Review and sync the tenant agent, workload access, remote destinations,
   team projects and DevEx bootstrap independently. Verify server URLs,
   deployer impersonation and cross-team denial before workload sync.

```yaml
# Agent record on hub-cluster
tenant: bu1
runtimeName: bu1-agent
namespace: bu1-agent
crdInstall: false
```

```yaml
# Member labels on each remote spoke
labels:
  agent_placement: hub
  agent_name: bu1-agent
  enable_workload_access: "true"
  enable_remote_destination: "true"
  enable_devex_bootstrap: "true"
```

```yaml
# Replace the workloads section of the tenancy record with approved destinations.
workloads:
  spoke-a:
    server: https://spoke-a.example.invalid:6443
    teams:
      - name: team-a
        namespaces: [team-a-staging]
  spoke-b:
    server: https://spoke-b.example.invalid:6443
    teams:
      - name: team-b
        namespaces: [team-b-staging]
```

The example servers are placeholders. For another tenant, use its own
namespace, runtime, tenancy, bootstrap project and reviewed team templates.
Add its organization ID to `harness-key.tenants` once. The bundled DevEx
templates select BU1.

## Platform and DevEx access

Platform controls membership, the [shared restricted defaults](../fleet/agents/default.yaml),
[BU1 permissions](../fleet/tenancy/spoke-staging/) and the
[reviewed ApplicationSets](../devex-team/bootstrap/). Require administrative
review on these paths. An ApplicationSet can choose the project for generated
Applications. See [Argo CD security guidance](https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/Security/).

The hub creates the narrow `bu1-devex-bootstrap` AppProject. It allows
ApplicationSets from the approved repository only in the selected agent
namespace. The tenant agent reads [workload records](../devex-team/workloads/)
for each explicitly enabled cluster key and generates manual Applications
under fixed team projects. The [locked default](../charts/gitops-agent/templates/default-appproject.yaml)
has no sources or destinations.

For the local example, [one Staging file](../fleet/tenancy/spoke-staging/spoke-staging.yaml)
supplies both workload access and team projects. The controller impersonates
a named deployer for each approved server and namespace pair. The destination
identity can impersonate several approved deployers. Test project restrictions
and each deployer's Kubernetes permissions independently.

## Where credentials belong

| Record | Purpose |
|---|---|
| `clusters/<spoke>` | Platform administration through the hub's restricted `fleet-secrets` store |
| `orgs/<tenant>/harness` | Registration key read by the tenant controller through a namespaced store |
| `destinations/<spoke>/<agent>` | Dedicated restricted connection for a hub-hosted tenant agent |

The [workshop](../workshop/2-clusters/hub.tf) installs, initializes and
seeds [OpenBao](../workshop/2-clusters/openbao/values.yaml) from
[Stage 1 identities](../workshop/1-harness-setup/identities.tf). The hub
[store](../workshop/2-clusters/openbao/stores/hub-cluster-store.yaml.tpl)
is restricted to the Platform agent namespace. Each spoke authenticates through
its own [JWT store](../workshop/2-clusters/openbao/stores/spoke-jwt-store.yaml.tpl).
Spokes in the same BU share the registration key, but have distinct agent tokens.

The examples use central keys in `hga-system`. The tenant agent namespace
receives a runtime token. On a spoke, a second scoped ESO controller reuses the
first installation's CRDs and webhook to build the workload destination locally.
No team receives the Platform credential.

The lab uses long-lived tokens and an in-memory backend. A restart requires
[recovery](../workshop/2-clusters/README.md#after-an-openbao-restart).
Production installations need a durable backend, tested recovery and separate
credential rotation and revocation procedures.

## Migration

Publish the shared chart, bootstrap and [fleet records](../fleet/) together.
The existing `fleet-registration` Application now reads [fleet/bootstrap/](../fleet/bootstrap/).
Carry over any approved member files into [fleet/members/](../fleet/members/).
The bundled examples stay inactive. The [hub agent values](../hub/account-agent.yaml)
include the `hub-admin` mapping for manual upgrades.

Prefer a fresh test hub for this revision. Existing Applications can survive
when a Git file disappears because the catalogs preserve resources and use
`create-update`. Before changing a running hub's revision, inventory the
previous account configuration, Teams Bootstrap and DevEx Applications.
Review owners and any Harness mappings before retiring them. Avoid two
Applications managing the same resources. Do not prune old agent or mapping
objects as a shortcut. Their finalizers can deregister Harness resources.

The new bootstrap project has no default Harness mapping. It replaces the
old broad BU1 bootstrap policy for new installs. A previous `bu1-admin` or
`devex-admin` mapping requires explicit review. Keep controllers and their
credentials available through [offboarding](../workshop/README.md#teardown).

## Chart versions

The [vendored package list](../charts/VENDORED-ADDONS) records upstream
versions and checksums. OpenBao lives under the workshop. The six custom charts
are [hub-bootstrap](../charts/hub-bootstrap/), [application-sets](../charts/application-sets/),
[eso-secrets](../charts/eso-secrets/), [gitops-agent](../charts/gitops-agent/),
[workload-access](../charts/workload-access/) and [agent-tenancy](../charts/agent-tenancy/).
Match your checkout to the Git revision the hub reads.
