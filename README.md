# Harness GitOps for Platform Engineering

How can one platform team onboard Kubernetes clusters consistently while
letting application teams deploy through their own Harness projects?

[Reference Architecture 1](docs/architecture.md) uses **one platform hub and
one GitOps agent per spoke**. The hub is the Kubernetes cluster that manages
the fleet. Each spoke is a workload cluster with its own Harness GitOps agent
and Argo CD instance.

- **Platform Engineering** registers clusters, installs agents and grants access.
- **Developer Experience (DevEx)** maintains the workload catalogue in Git
  and the ApplicationSets that generate team Applications on each spoke.
- **Application teams** follow and manage workloads in their assigned projects
  and namespaces.

[Read the architecture](docs/architecture.md) · [Run the workshop](workshop/README.md) · [Deploy Hello](devex-team/README.md#roll-out-staging)

## How the workshop works

The k3d workshop starts with **Staging** in the Harness organisation
**Business Unit 1** (`bu1`). **Prod** is an optional second test cluster.
It demonstrates adding another spoke. The workshop does not promote Hello to Prod.

![The hub reads Git and registers Staging. Each spoke controller uses the BU1 key to register its own agent. Check both agents before enabling the optional Prod spoke.](docs/diagrams/platform.svg)

1. **Register Staging.** Platform provisions the cluster and stores its
   connection in the fleet secret store. The hub reads the
   [member file](fleet-registration/fleet-members/hga-hub-agent/cluster-members/spoke-staging.yaml)
   and registers Staging with hub Argo CD.
2. **Connect the agent.** Hub Argo CD installs the spoke components. The
   local controller registers the agent with Harness using the BU1 key.
   The agent connects with its own runtime token.
3. **Grant team access.** The hub syncs Teams Bootstrap and DevEx Bootstrap
   under `platform-admin`. They create the team namespaces, permissions and
   Harness project mappings. Platform reviews access changes in Git.
4. **Deploy Hello.** Spoke Argo CD reads the DevEx catalogue and deploys Hello
   in `team-a-staging`. Team B has an ApplicationSet and no sample workload.

Every step after the cluster is provisioned syncs automatically.
[Check the rollout](devex-team/README.md#roll-out-staging) once Staging is up.

## Who manages secrets

In the [k3d workshop](workshop/2-clusters/README.md), OpenTofu installs and
seeds OpenBao on the hub before GitOps starts. GitOps installs External
Secrets Operator (ESO) and manages the ExternalSecrets. The workshop waits
for ESO before creating the hub and spoke stores.

Outside k3d, provide [approved stores](charts/fleet-secret/README.md#how-the-harness-key-works)
for cluster connections and Harness keys. OpenBao is a workshop dependency.
