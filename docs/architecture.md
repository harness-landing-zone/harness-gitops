# Reference Architecture 1 · One platform hub, one GitOps agent per spoke

Use this model when Platform Engineering needs to bring several Kubernetes
clusters into Harness consistently. Installing shared infrastructure requires
broad Kubernetes permissions. An agent connecting to Harness needs only its
own runtime token.

**Centralize cluster administration and give each spoke a local identity.**
Running everything through one privileged hub identity would give routine
operations the same reach as a change to fleet-wide permissions. Here the
hub installs and maintains the platform. A controller on each spoke handles
agent registration, and the runtime operates within its own namespace.

[Architecture diagram](diagrams/platform.svg) · [Run the workshop](../workshop/README.md)

## From Staging to Prod

Suppose Business Unit 1 (`bu1`) needs the same GitOps setup on two clusters.
Platform starts with [Staging](../fleet-registration/fleet-members/hga-hub-agent/cluster-members/spoke-staging.yaml).
Two registrations serve different purposes.

1. **Register the cluster with the hub.** Provisioning writes the Staging API
   connection to `clusters/spoke-staging` in hub OpenBao. [Fleet Members](../fleet-registration/bootstrap/fleet-members.yaml)
   reads the member file. Hub External Secrets Operator (ESO) creates the
   [cluster Secret](../charts/fleet-secret/templates/remote-cluster-secret.yaml)
   that gives Argo CD access to Staging.
2. **Register the agent with Harness.** [Fleet Member Bootstrap](../fleet-registration/bootstrap/fleet-member-bootstrap.yaml)
   selects the registered cluster. Hub Argo CD installs the [spoke components](../fleet-registration/spoke-bootstrap/values.yaml).
   The local controller registers [the Staging agent](../fleet-registration/spoke-bootstrap/agents/spoke-staging/agent-staging.yaml)
   as `spoke_staging` in BU1 and writes `spoke-staging-token`.

Check the hub and Staging agents for `Healthy=True` in Kubernetes and a
connected status in Harness. The [hub health rule](../hub/account-agent.yaml)
can report success as soon as an agent identifier exists.

Only then [enable Prod](../workshop/README.md#optional-prod). The
[Prod example](../fleet-registration/fleet-members/hga-hub-agent/cluster-members/spoke-prod.yaml.example)
is inactive until published as `spoke-prod.yaml`. Prod gets a separate
connection at `clusters/spoke-prod`, its own [agent](../fleet-registration/spoke-bootstrap/agents/spoke-prod/agent-prod.yaml)
`spoke_prod` and token `spoke-prod-token`. Recheck both spokes. **Staging
first is a manual onboarding decision.** Once both are active, changes to
the shared catalogue can reach both on the same Git revision.

## What Platform owns

Platform owns fleet membership, cluster access, shared infrastructure,
namespaces, role-based access control (RBAC) and offboarding.

| Component | Responsibility and reason for its permissions |
|---|---|
| Hub Argo CD | Uses [`platform-admin`](../charts/hub-bootstrap/templates/root-appset.yaml) and a [cluster-admin connection per spoke](../workshop/2-clusters/k3d.sh) to install namespaces, CRDs, controllers and RBAC consistently across clusters. |
| Spoke `hga-system` | ESO supplies the BU1 key to the local Harness GitOps Agent controller. Reconciling the [agent resource](../charts/agent-onboarding/templates/harness.yaml) locally lets the controller issue the runtime Secret without sending it through the hub. |
| Spoke `workload-agent` | The agent and Argo CD run with [cluster roles and the implicit in-cluster destination disabled](../fleet-registration/spoke-bootstrap/agents/default/agents.yaml). A [local Role](../charts/agent-onboarding/templates/agent-rbac.yaml) lets the agent watch Deployments and StatefulSets in its own namespace for health checks. |

**The handoff is a healthy, registered agent.** The [default AppProject](../charts/agent-onboarding/templates/appprojects.yaml)
allows no sources or destinations. Workload delivery would require separate
authorization for destinations, namespaces and permissions.

## Where credentials belong

Git records membership, chart settings and secret paths so reviewers can
see what will change without handling credentials. The [hub controller](../workshop/2-clusters/hub.tf)
uses the account key in `hga-system/harness-api-key-secret`. [Hub ESO](../addons/openbao-store/store.yaml)
reads the Kubernetes connections from OpenBao on the hub.

The [workshop script](../workshop/2-clusters/k3d-openbao.sh) seeds only
`tenant_controller_tokens["bu1"]` from [Stage 1](../workshop/1-harness-setup/README.md)
at `orgs/bu1/harness`, property `api_key`. Each [spoke store](../charts/fleet-secret/templates/org-key.yaml)
uses TLS and its own JWT role. OpenBao checks that cluster’s signing keys,
service account and audience. Each role can read the BU1 key but cannot read
cluster connections. ESO writes `hga-system/harness-api-key-bu1` locally.

Sharing one [BU1 identity](../workshop/1-harness-setup/business-units.tf)
avoids issuing a Harness API key per cluster. **The spokes are not fully
isolated.** The Staging runtime token identifies just that agent. Exposure
of the BU1 key can affect agents across the organization, including Prod.
Rotation requires checking both controllers. A compromised hub or an unsafe
change to its trusted Git revision can affect every registered cluster.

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

[Hub installation](../workshop/2-clusters/hub.tf) and the
[spoke catalogue](../fleet-registration/spoke-bootstrap/values.yaml) pin the
upstream controller chart to `0.1.1` and `gitops-helm` to `1.3.0`.
Hub and spokes use ESO `2.15.0`. The [hub add-ons](../addons/bootstrap/addons.yaml)
pin the OpenBao chart to `0.30.8` (OpenBao `2.7.3`). The retained local
controller chart is also `0.1.1`, while the workshop installs it from upstream.

The local charts use public release versions. `agent-onboarding` `0.1.1`
matches the tested reference. `application-sets` `0.1.1` uses explicit spoke
prefixes and public sources. `fleet-secret` `0.1.0` covers remote registration
and org-key delivery. `hub-bootstrap` `0.1.0` provides the public Git bootstrap.
