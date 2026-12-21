# Reference Architecture 1 · One platform hub, one GitOps agent per spoke

Choose this model when Platform Engineering manages several Kubernetes
clusters and needs the same onboarding process for each. The hub needs broad
permissions to install controllers and grant access. Giving every GitOps
runtime that same identity would let a mistake on one cluster affect others.

**The hub manages the fleet. Each spoke registers its own agent.** The local
controller handles registration and cleanup. The agent connects to Harness
with its own token and runs with namespace-scoped Kubernetes permissions.

[Architecture diagram](diagrams/platform.svg) · [Run the workshop](../workshop/README.md)

## From Staging to Prod

Suppose Business Unit 1 (`bu1`) needs the same GitOps setup on two clusters.
Hub Argo CD reads [bootstrap/](../bootstrap/) at a published Git revision
and installs the shared services. Platform starts with [Staging](../fleet-registration/fleet-members/hga-hub-agent/cluster-members/spoke-staging.yaml)
and checks two separate registrations.

1. **Register the cluster with the hub.** Provisioning writes the Staging
   connection to `clusters/spoke-staging` in hub OpenBao. [Fleet Members](../fleet-registration/bootstrap/fleet-members.yaml)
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
| BU1 bootstrap | The hub reconciles Teams Bootstrap and DevEx Bootstrap under [`bu1-admin`](../addons/control-plane/hub-cluster/gitops-agents-config/account-agent/values.yaml). The mapping exposes these Applications in BU1 GitOps Admin. Harness roles determine who can view or sync them. |
| Spoke `hga-system` | ESO supplies the BU1 key to the Harness GitOps Agent controller. It reconciles the [agent resource](../charts/agent-onboarding/templates/harness.yaml) locally, so the runtime token stays on the spoke. |
| Spoke `workload-agent` | [Runtime defaults](../fleet-registration/spoke-bootstrap/agents/default/agents.yaml) disable cluster roles and the implicit in-cluster destination. A [local Role](../charts/agent-onboarding/templates/agent-rbac.yaml) lets the agent watch Deployments and StatefulSets in its namespace for health checks. |

[Platform team access](../fleet-registration/spoke-bootstrap/workloads/)
creates the approved namespaces and a separate deployer in each namespace
on an opted-in spoke. Platform also registers the public workshop repository
from the spoke's `repo_url` annotation. The
[default AppProject](../charts/agent-onboarding/templates/appprojects.yaml)
allows no sources or destinations. Staging has one explicit workload
destination with read-only cache access and mandatory impersonation of
the deployer selected by a reviewed team AppProject. The hub's dedicated
DevEx Application tracks the control manifests and needs a manual Platform
sync. The [Staging example](../devex-team/README.md) describes the two syncs
and the team access checks.

## Where credentials belong

Git records membership, chart settings and secret paths for review.
The [hub controller](../workshop/2-clusters/hub.tf) uses the account key in
`hga-system/harness-api-key-secret` to register the hub agent. [Hub ESO](../addons/control-plane/hub-cluster/openbao-store/store.yaml)
reads the Kubernetes connections from hub OpenBao.

The [workshop script](../workshop/2-clusters/k3d-openbao.sh) seeds only
`tenant_controller_tokens["bu1"]` from [Stage 1](../workshop/1-harness-setup/README.md)
at `orgs/bu1/harness`, property `api_key`. Each [spoke store](../charts/fleet-secret/templates/org-key.yaml)
uses TLS and its own JWT role, `spoke-staging-bu1` or `spoke-prod-bu1`.
OpenBao checks the cluster's signing keys, service account and audience.
Each role can read the BU1 key but cannot read cluster connections.
ESO writes `hga-system/harness-api-key-bu1` locally.

Sharing one [BU1 identity](../workshop/1-harness-setup/business-units.tf)
avoids issuing a Harness API key per cluster. **Isolation is partial.**
The Staging runtime token identifies only that agent. A leaked BU1 key
can affect agents across the organization, including Prod. Rotation requires
checking both controllers. A compromised hub or an unsafe change to its
trusted Git revision can affect every registered cluster.

## Operating costs and alternatives

- Each spoke adds a controller, ESO, Argo CD and an agent to monitor and
  upgrade. The hub needs access to every spoke API. Each spoke needs access
  to hub OpenBao for key refresh.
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
[Development OpenBao](../addons/defaults/openbao/values.yaml) loses data
and trust configuration on restart, requiring [manual recovery](../workshop/2-clusters/README.md#after-an-openbao-restart).
The lab uses long-lived cluster-admin tokens. Production use would require
a durable store, tested recovery and a review of access and credential rotation.

A fresh public install, both spokes running together, recovery and teardown
still need [live verification](../workshop/README.md#fresh-test-checklist).

## Chart versions

The workshop keeps its Helm charts in [charts/](../charts/). [OpenTofu](../workshop/2-clusters/hub.tf)
installs the hub controller, account agent and bootstrap chart from the
local checkout. Hub Argo CD reads the [hub add-ons](../addons/bootstrap/addons.yaml)
and [spoke catalogue](../fleet-registration/spoke-bootstrap/values.yaml)
from the configured public Git revision. Use the same revision in both places.

| Vendored chart | Version | Installed on |
|---|---|---|
| `charts/harness-gitops-agent-controller` | `0.1.1` | Hub and spokes |
| `charts/gitops-helm` | `1.3.0` | Hub and spokes |
| `charts/external-secrets` | `2.15.0` | Hub and spokes |
| `charts/openbao` | `0.30.8` (OpenBao `2.7.3`) | Hub only |

[Package sources and checksums](../charts/VENDORED-ADDONS) record the
upstream versions. Bootstrap needs no public Helm index. The clusters
still need registry access to pull container images.

The workshop also uses `hub-bootstrap` `0.1.0` for the root ApplicationSet,
`application-sets` `0.1.1` for the catalogues, `fleet-secret` `0.1.0` for
cluster registration, org-key delivery and the spoke repository entry.
`teams-bootstrap` `0.2.0` manages namespace access and
`agent-onboarding` `0.1.1` manages the spoke agent resources.
