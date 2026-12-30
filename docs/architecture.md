# Reference Architecture 1 · One platform hub, one GitOps agent per spoke

Choose this model when Platform Engineering manages several Kubernetes
clusters and needs the same onboarding process for each. The hub needs broad
permissions to install controllers and grant access. Giving every GitOps
runtime that same identity would let a mistake on one cluster affect others.

**The hub manages the fleet. Each spoke registers its own agent.** The local
controller handles registration and cleanup. The agent connects to Harness
with its own token and runs with namespace-scoped Kubernetes permissions.

[Cluster and agent registration diagram](diagrams/platform.svg) · [Run the workshop](../workshop/README.md)

## From Staging to Prod

Suppose Business Unit 1 (`bu1`) needs the same GitOps setup on two clusters.
Hub Argo CD reads [bootstrap/](../bootstrap/) at a published Git revision
and installs the shared services. Platform starts with [Staging](../fleet-registration/fleet-members/hga-hub-agent/cluster-members/spoke-staging.yaml)
and checks two separate registrations.

1. **Register the cluster with the hub.** Provisioning writes the Staging
   connection to `clusters/spoke-staging` in the fleet store. [Fleet Members](../fleet-registration/bootstrap/fleet-members.yaml)
   reads the member file. External Secrets Operator (ESO) on the hub creates the
   [cluster Secret](../charts/fleet-secret/templates/remote-cluster-secret.yaml)
   that gives Argo CD access to Staging.
2. **Register the agent with Harness.** [Fleet Member Bootstrap](../fleet-registration/bootstrap/fleet-member-bootstrap.yaml)
   selects the cluster. Hub Argo CD installs the [controller, ESO and runtime](../fleet-registration/spoke-bootstrap/values.yaml).
   The local controller registers [the Staging agent](../fleet-registration/spoke-bootstrap/agents/spoke-staging/agent-staging.yaml)
   as `spoke_staging` in BU1 and writes `spoke-staging-token`.

Check the hub and Staging agents for `Healthy=True` in Kubernetes and a
connected status in Harness. The [hub health rule](../hub/account-agent.yaml)
can report success as soon as an agent identifier exists.

Only then [enable Prod](../workshop/README.md#optional-prod). The
[Prod example](../fleet-registration/fleet-members/hga-hub-agent/cluster-members/spoke-prod.yaml.example)
is inactive until published as `spoke-prod.yaml`. Prod gets a separate
connection at `clusters/spoke-prod`, its own [agent](../fleet-registration/spoke-bootstrap/agents/spoke-prod/agent-prod.yaml)
`spoke_prod` and token `spoke-prod-token`. Recheck both spokes.

**Staging first is a manual check.** Once Prod joins, a shared catalogue
change can reach both clusters on the same Git revision.

## What Platform owns

Platform owns fleet membership, cluster access, shared infrastructure,
namespaces, role-based access control (RBAC) and offboarding.

| Component | Responsibility and reason for its permissions |
|---|---|
| Hub Argo CD | Uses [`platform-admin`](../charts/hub-bootstrap/templates/root-appset.yaml) for fleet infrastructure and a [cluster-admin connection per spoke](../workshop/2-clusters/k3d.sh). |
| BU1 bootstrap | The hub reconciles Teams Bootstrap and DevEx Bootstrap under [`bu1-admin`](../addons/control-plane/hub-cluster/gitops-agents-config/account-agent/values.yaml). The mapping targets BU1 GitOps Admin. Verify visibility and sync permissions with the intended Harness roles. |
| Spoke `hga-system` | ESO supplies the BU1 key to the local agent controller. Its [ClusterRole](../charts/harness-gitops-agent-controller/templates/clusterrole.yaml) and [binding](../charts/harness-gitops-agent-controller/templates/clusterrolebinding.yaml) allow it to read, list, watch, create, patch and update Secrets in every namespace. |
| Spoke `workload-agent` | [Runtime defaults](../fleet-registration/spoke-bootstrap/agents/default/agents.yaml) disable cluster roles and the implicit in-cluster destination. The [agent Role](../charts/gitops-helm/templates/gitops-agent/role.yaml) permits writes to Secrets and Argo CD objects in this namespace. A [second Role](../charts/agent-onboarding/templates/agent-rbac.yaml) supports health checks. |

On Staging, Platform manually syncs [Teams Bootstrap](../fleet-registration/spoke-bootstrap/workloads/)
first, then DevEx Bootstrap. The spoke's `repo_url` and `repo_revision`
annotations select the platform charts. The [spoke settings](../fleet-registration/spoke-bootstrap/workloads/spoke-staging/values.yaml)
select the DevEx repository and revision for the team list, workload
catalogue and manifests. DevEx Bootstrap registers `devex.repository.url`
with spoke Argo CD. The [default AppProject](../charts/agent-onboarding/templates/appprojects.yaml)
allows no sources or destinations.

## Platform and DevEx access

Platform owns fleet membership, the spoke settings and charts, and approves
changes to the [team access list](../devex-team/bootstrap/teams-bootstrap/staging-cluster.yaml).
DevEx maintains the workload catalogue and spoke ApplicationSets. In this
shared repository, protect the platform paths and require review of access
changes. The Git URL alone cannot separate those responsibilities.

Staging requires a matching service account for every sync. The workload
destination can impersonate four team deployers and, after DevEx Bootstrap,
[`devex-appsets`](../charts/devex-bootstrap/templates/access.yaml) in
`workload-agent`. That fifth identity can create, update and patch ApplicationSets.
Anyone who can change [the DevEx ApplicationSet](../devex-team/bootstrap/workloads-appset.yaml)
and sync `devex-staging-cluster` can select other projects for generated
Applications. Each project's restrictions still apply. Treat this as
[administrative access to spoke Argo CD](https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/Security/).

**The workshop shares a Harness project across two trust levels.** Both
[hub `bu1-admin`](../addons/control-plane/hub-cluster/gitops-agents-config/account-agent/values.yaml)
and [spoke `devex-admin`](../charts/devex-bootstrap/templates/project.yaml)
map to `bu1gitopsadmin`. Project-wide permissions can therefore extend to
the hub bootstrap Applications. The mapping alone grants no permissions.
Keep hub sync, platform chart changes and cluster-admin credentials with
Platform. DevEx can administer spoke Argo CD without Kubernetes cluster-admin.
For independent administration, use separate Harness projects and role
assignments for hub bootstrap and spoke DevEx. The example does not
implement that separation. Check inherited access before the
[Staging rollout](../devex-team/README.md#roll-out-staging).

## Where credentials belong

Git records membership, chart settings and secret paths for review.
The [hub controller](../workshop/2-clusters/hub.tf) uses the account key in
`hga-system/harness-api-key-secret` to register the hub agent. Hub ESO reads
cluster connections through `ClusterSecretStore/fleet-secrets`, which is
restricted to `hga-hub-agent`.

The [k3d workshop](../workshop/2-clusters/openbao.tf) installs OpenBao on the
hub before GitOps starts. GitOps installs ESO and manages ExternalSecrets.
OpenTofu waits for ESO on each cluster before creating the
[hub store](../workshop/2-clusters/openbao/stores/hub-cluster-store.yaml.tpl)
or [spoke store](../workshop/2-clusters/openbao/stores/spoke-jwt-store.yaml.tpl).
Other environments can supply their own [stores and records](../charts/fleet-secret/README.md#how-the-harness-key-works).

The [workshop script](../workshop/2-clusters/k3d-openbao.sh) seeds only
`tenant_controller_tokens["bu1"]` from [Stage 1](../workshop/1-harness-setup/README.md)
at `orgs/bu1/harness`, property `api_key`. Each spoke store
uses TLS and its own JWT role, `spoke-staging-bu1` or `spoke-prod-bu1`.
At login, ESO sends its service-account JWT to hub OpenBao. OpenBao verifies
the signature with the spoke's public keys and checks the issuer, subject
and audience. Each spoke role can read the BU1 key but cannot read the
separate cluster-admin connection records under `clusters/`.
The [Harness key ExternalSecret](../charts/fleet-secret/templates/harness-key.yaml)
writes `hga-system/harness-api-key-bu1` locally.

Sharing one [BU1 identity](../workshop/1-harness-setup/business-units.tf)
avoids issuing a Harness API key per cluster. **Isolation is partial.**
The Staging runtime token identifies only that agent. A leaked BU1 key
can affect agents across the organization, including Prod. Rotation requires
checking both controllers. A compromised hub or an unsafe change to its
trusted Git revision can affect every registered cluster.

## Operating costs and alternatives

- Each spoke adds a controller, ESO, Argo CD and an agent to monitor and
  upgrade. The hub needs access to every spoke API. Each spoke needs access
  to its key backend for refresh. In k3d this is OpenBao on the hub.
- Removing a member file leaves the registration in place. Deleting its
  ExternalSecret can remove hub access. [Offboard the agent](../workshop/README.md#teardown)
  while its controller and credentials are available.
- For a single cluster, a local installation avoids fleet infrastructure.
  A central controller can be simpler when one trusted operator manages all
  registrations and can handle remote token delivery. If environments need
  independent administration, a shared BU1 key and a common privileged hub
  are a poor fit.

## Workshop limits and evidence

These manifests describe a k3d lab. Prod is a second test cluster.
[In-memory OpenBao](../workshop/2-clusters/openbao/values.yaml) loses records
and authentication policies on restart, requiring [manual recovery](../workshop/2-clusters/README.md#after-an-openbao-restart).
The lab uses long-lived cluster-admin tokens. Production use would require
a durable store, tested recovery and a review of access and credential rotation.

A fresh public install, both spokes running together, recovery and teardown
still need [live verification](../workshop/README.md#fresh-test-checklist).

## Chart versions

The GitOps charts live in [charts/](../charts/). [OpenTofu](../workshop/2-clusters/hub.tf)
installs the hub controller, account agent and bootstrap chart from the
local checkout. Hub Argo CD reads the [hub add-ons](../addons/bootstrap/addons.yaml)
and [spoke catalogue](../fleet-registration/spoke-bootstrap/values.yaml)
from the configured public Git revision. Use the same revision in both places.

| Vendored chart | Version | Installed on |
|---|---|---|
| `charts/harness-gitops-agent-controller` | `0.1.1` | Hub and spokes |
| `charts/gitops-helm` | `1.3.0` | Hub and spokes |
| `charts/external-secrets` | `2.15.0` | Hub and spokes |
| `workshop/2-clusters/openbao/chart` | `0.30.8` (OpenBao `2.7.3`) | k3d hub via OpenTofu |

[Package sources and checksums](../charts/VENDORED-ADDONS) record the
upstream versions. Bootstrap needs no public Helm index. The clusters
still need registry access to pull container images.

The [GitOps chart values](../charts/gitops-helm/values.yaml) override the
[Argo CD subchart](../charts/gitops-helm/charts/argo-cd/Chart.yaml) appVersion
`v3.1.8` with `global.image`. The workshop renders
`docker.io/harness/argocd:v3.5.3` and `harness/gitops-agent:v0.128.0`.

| Workshop chart | Version | Purpose |
|---|---|---|
| `hub-bootstrap` | `0.1.0` | Root ApplicationSet |
| `application-sets` | `0.2.0` | Hub, spoke and team catalogues |
| `fleet-secret` | `0.4.0` | Cluster registration, Harness key, repository and workload destination |
| `agent-onboarding` | `0.1.1` | Spoke agent and locked default project |
| `gitops-agents-config` | `0.1.0` | Hub business-unit projects and mappings |
| `teams-bootstrap` | `0.3.0` | Team namespaces, deployers, projects and mappings |
| `devex-bootstrap` | `0.1.0` | Spoke DevEx access, project, mapping and entry ApplicationSet |
