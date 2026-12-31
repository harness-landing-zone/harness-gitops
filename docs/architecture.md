# Reference Architecture 1 · One platform hub, one GitOps agent per spoke

Platform Engineering manages a fleet of Kubernetes clusters from one
central cluster, the **hub**. Each workload cluster is a **spoke**.
The hub and each spoke run their own Harness GitOps agent and Argo CD
instance. The hub agent registers at account scope in Harness. Each spoke
agent registers in the Harness organisation that uses the cluster.

In the workshop, the hub installs the Staging agent and configures team
access. Developer Experience (DevEx) manages the application catalogue on
Staging. Team A can then deploy Hello through its Harness project without
needing access to the hub.

[Registration diagram](diagrams/platform.svg) · [Run the workshop](../workshop/README.md) · [Deploy Hello](../devex-team/README.md#roll-out-staging)

## When to use this architecture

Choose this model when several clusters need the same onboarding process
and each cluster should run its own application deployments. Platform needs
administrative access to the spokes. Each spoke runtime uses a separate
token and namespace-scoped Kubernetes permissions.

For a single cluster, a local installation avoids the cost of a hub. A
central controller can simplify registration if one trusted operator can
manage remote token delivery. If environments require independent
administration, the workshop's shared controller key and privileged hub
are a poor fit.

## How it works

1. **Platform registers the spoke.** Hub Argo CD reads the fleet membership
   files in Git and connects to the spoke's Kubernetes API.
2. **The spoke connects to Harness.** Hub Argo CD installs the agent
   controller and runtime. The controller registers the agent with Harness
   and writes the token the runtime uses to connect.
3. **Platform grants access.** Platform reviews the team list in Git. Two
   hub Applications then create the team permissions and enable the DevEx
   catalogue on the spoke.
4. **Teams deploy locally.** DevEx lists workloads in the catalogue in Git.
   Spoke Argo CD generates and syncs an Application for each one. Team A
   follows Hello in its own Harness project.

## Roles and responsibilities

| Team | Responsibilities | Where |
|---|---|---|
| Platform Engineering | Manage fleet membership, shared infrastructure, agents, namespaces, permissions and offboarding | Hub and platform components on each spoke |
| DevEx | Maintain the workload catalogue and the ApplicationSets that generate team Applications | Git and the spoke's Argo CD instance |
| Application teams | Follow and manage applications within the access granted to their team | Assigned Harness projects and Kubernetes namespaces |

## How a spoke joins the fleet

The workshop starts with [Staging](../fleet-registration/fleet-members/hga-hub-agent/cluster-members/spoke-staging.yaml)
in Business Unit 1 (`bu1`). Hub Argo CD reads [bootstrap/](../bootstrap/)
at a published Git revision. Two registrations take place.

1. **Register the cluster with the hub.** Provisioning writes the Staging
   connection to `clusters/spoke-staging` in the fleet store. [Fleet Members](../fleet-registration/bootstrap/fleet-members.yaml)
   reads the member file. External Secrets Operator (ESO) on the hub creates the
   [cluster Secret](../charts/fleet-secret/templates/remote-cluster-secret.yaml)
   that gives Argo CD access to Staging.
2. **Register the agent with Harness.** [Fleet Member Bootstrap](../fleet-registration/bootstrap/fleet-member-bootstrap.yaml)
   selects the cluster. Hub Argo CD installs the [controller, ESO and runtime](../fleet-registration/spoke-bootstrap/values.yaml).
   Spoke ESO delivers the BU1 key to the local controller. The controller
   registers [the Staging agent](../fleet-registration/spoke-bootstrap/agents/spoke-staging/agent-staging.yaml)
   as `spoke_staging` in BU1 and writes `spoke-staging-token`.

Check the hub and Staging agents for `Healthy=True` in Kubernetes and a
connected status in Harness. The [hub health rule](../hub/account-agent.yaml)
can report success as soon as an agent identifier exists.

### Optional second spoke

After verifying Staging, Platform can [enable Prod](../workshop/README.md#optional-prod).
The [Prod member](../fleet-registration/fleet-members/hga-hub-agent/cluster-members/spoke-prod.yaml.example)
is inactive until published as `spoke-prod.yaml`. Prod gets a separate
connection at `clusters/spoke-prod`, its own [agent](../fleet-registration/spoke-bootstrap/agents/spoke-prod/agent-prod.yaml)
`spoke_prod` and token `spoke-prod-token`. Recheck both spokes.

Prod demonstrates adding a second test cluster. The example enables the
four infrastructure Applications only. It does not configure the DevEx
catalogue or promote Hello. **Staging first is a manual check.** Once
Prod joins, a shared catalogue change can reach both spokes at the same
Git revision.

## How applications are delivered

Registering Staging also starts the [Hello rollout](../devex-team/README.md#roll-out-staging).
An Argo CD Application describes what to deploy and where. An ApplicationSet
generates Applications from inputs such as the team workload list.

The following Applications sync automatically. The first two run on the hub
and target Staging. The remaining three run on Staging. Each one retries
until the resources it needs exist, so early sync errors are expected on a
new spoke.

| Step | Owner and location | Application | Result |
|---|---|---|---|
| 1 | Platform on the hub | `spoke-staging-teams-bootstrap` | Creates [team namespaces and deployers](../fleet-registration/spoke-bootstrap/workloads/), Argo CD projects, Harness mappings and a restricted local cluster connection. |
| 2 | Platform on the hub | `spoke-staging-devex-bootstrap` | Registers the DevEx Git repository and installs the DevEx project, mapping and entry ApplicationSet. |
| 3 | DevEx on Staging | `devex-staging-cluster` | Installs the [ApplicationSet](../devex-team/bootstrap/workloads-appset.yaml) that selects the Staging catalogue. |
| 4 | DevEx on Staging | `workloads-staging-cluster` | Renders the [catalogue](../devex-team/bootstrap/workloads/staging-cluster.yaml) into one ApplicationSet per team. Only Team A lists a workload. |
| 5 | Team A on Staging | `team-a-staging-hello` | Deploys the [Hello Deployment and Service](../devex-team/apps/team-a/staging/) in `team-a-staging` using `team-a-staging-deployer`. |

[Stage 1](../workshop/1-harness-setup/README.md) creates three BU1 projects
by default. DevEx manages the catalogue in `bu1gitopsadmin`. Teams A and B
use `team_a` and `team_b` for their workloads. Team B has an empty workload
list, so its ApplicationSet generates no Applications.

The registered spoke's `repo_url` and `repo_revision` annotations select the
platform charts. The [spoke settings](../fleet-registration/spoke-bootstrap/workloads/spoke-staging/values.yaml)
select the DevEx repository and revision for team access, the catalogue
and workload manifests. When both sources share one repository, keep them
on the same revision. The workshop uses `main` for both.

**Git review is the approval step.** A merged change to the charts, team list,
catalogue or workload manifests reaches the cluster without another check.
To require a manual sync as well, for example in production, set
`manualSync: true` on the entry in the [spoke catalogue](../fleet-registration/spoke-bootstrap/values.yaml)
or the [workload catalogue](../devex-team/bootstrap/workloads/staging-cluster.yaml).

## Platform and DevEx access

Platform approves changes to the [team access list](../devex-team/bootstrap/teams-bootstrap/staging-cluster.yaml).
Protect the platform paths in Git and require review of access changes.
The shared repository URL alone cannot separate the teams' permissions.

| Component | Kubernetes access |
|---|---|
| Hub Argo CD | Uses [`platform-admin`](../charts/hub-bootstrap/templates/root-appset.yaml) and a [cluster-admin connection per spoke](../workshop/2-clusters/k3d.sh) to install infrastructure and grant access. |
| Spoke controller in `hga-system` | Its [ClusterRole](../charts/harness-gitops-agent-controller/templates/clusterrole.yaml) and [binding](../charts/harness-gitops-agent-controller/templates/clusterrolebinding.yaml) allow it to read, list, watch, create, patch and update Secrets in all namespaces. |
| Spoke runtime in `workload-agent` | [Runtime defaults](../fleet-registration/spoke-bootstrap/agents/default/agents.yaml) disable cluster roles and the implicit in-cluster destination. The [agent Role](../charts/gitops-helm/templates/gitops-agent/role.yaml) permits writes to Secrets and Argo CD objects in this namespace. A [second Role](../charts/agent-onboarding/templates/agent-rbac.yaml) supports health checks. |

The [default AppProject](../charts/agent-onboarding/templates/appprojects.yaml)
allows no sources or destinations. The [team AppProjects](../charts/teams-bootstrap/templates/projects.yaml)
allow Deployments and Services in each team's approved namespaces.

Spoke Argo CD requires a matching service account for each sync. The workload
destination can impersonate four team deployers and, after DevEx Bootstrap,
[`devex-appsets`](../charts/devex-bootstrap/templates/access.yaml) in
`workload-agent`. That fifth identity can create, update and patch ApplicationSets.
Anyone who can merge a change to [the DevEx ApplicationSet](../devex-team/bootstrap/workloads-appset.yaml)
can select other projects for generated Applications. Each project's
restrictions still apply. Treat this as
[administrative access to spoke Argo CD](https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/Security/).

The hub has one [project mapping](../addons/control-plane/hub-cluster/gitops-helm/values.yaml).
It maps `platform-admin` to `gitops_reference/gitops_admin`. This AppProject
allows all destinations and resource kinds. Restrict hub sync and edit access
to Platform and review the generated manifests before merging access changes.

On Staging, [`devex-admin`](../charts/devex-bootstrap/templates/project.yaml)
maps to `bu1/bu1gitopsadmin`. The team projects map to `bu1/team_a` and
`bu1/team_b`. Keep BU1 role assignments scoped to the appropriate projects
and check inherited roles before the [Staging rollout](../devex-team/README.md#roll-out-staging).
Project mappings alone grant no user permissions.

## Credentials and security boundaries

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
can affect agents across the organisation, including Prod if enabled.
When rotating the key, check every spoke controller. A compromised hub
or an unsafe change to its trusted Git revision can affect every
registered cluster.

## Operational considerations and limitations

- Each spoke adds a controller, ESO, Argo CD and an agent to monitor and
  upgrade. The hub needs access to every spoke API. Each spoke needs access
  to its key backend for refresh. In k3d this is OpenBao on the hub.
- Removing a member file leaves the registration in place. Deleting its
  ExternalSecret can remove hub access. [Offboard the agent](../workshop/README.md#teardown)
  while its controller and credentials are available.
- The k3d lab uses long-lived cluster-admin tokens and
  [in-memory OpenBao](../workshop/2-clusters/openbao/values.yaml). A restart
  loses the records and authentication policies and requires
  [manual recovery](../workshop/2-clusters/README.md#after-an-openbao-restart).
  Production use requires a durable store, tested recovery and a review
  of access and credential rotation.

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
| `teams-bootstrap` | `0.3.0` | Team namespaces, deployers, projects and mappings |
| `devex-bootstrap` | `0.1.0` | Spoke DevEx access, project, mapping and entry ApplicationSet |
