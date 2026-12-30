# Harness GitOps for Platform Engineering

Platform Engineering uses one hub to register clusters and install shared
infrastructure. Each spoke runs a namespaced GitOps agent with Argo CD and
its own runtime token. The local workshop starts with **Staging**. **Prod**
is an optional second test cluster. Both use the Harness organization
**Business Unit 1** (identifier `bu1`).

[Reference Architecture 1](docs/architecture.md) · [Run the workshop](workshop/README.md) · [Registration diagram](docs/diagrams/platform.svg)

![Staging first. Create or reuse Harness identities, bootstrap the hub from public Git, then register Staging. Check both agents before enabling Prod. Each spoke uses a separate cluster connection, a read-only role for the BU1 key in hub OpenBao and its own runtime token.](docs/diagrams/platform.svg)

## Who manages secrets

In the [k3d workshop](workshop/2-clusters/README.md), OpenTofu installs and
seeds OpenBao on the hub before GitOps starts. GitOps installs External
Secrets Operator (ESO) and manages the ExternalSecrets. The workshop waits
for ESO before creating the hub and spoke stores.

Outside k3d, provide [approved stores](charts/fleet-secret/README.md#how-the-harness-key-works)
for cluster connections and Harness keys. OpenBao is a workshop dependency.
Use a fresh lab if Argo CD previously managed OpenBao.

## How a spoke joins

1. Platform provisions the spoke and stores its Kubernetes connection in the fleet secret store.
2. **Fleet Members** reads a [member file](fleet-registration/fleet-members/hga-hub-agent/cluster-members/spoke-staging.yaml).
   External Secrets creates the Argo CD cluster Secret on the hub.
3. **Fleet Member Bootstrap** uses that Secret to install the controller,
   External Secrets and [the agent with Argo CD](fleet-registration/spoke-bootstrap/agents/spoke-staging/agent-staging.yaml).
4. Each spoke’s `harness-key` Application delivers the BU1 key through its
   own read-only store. The local controller registers the agent. The namespaced runtime
   connects to Harness with its own token.

Platform hands over a healthy, registered agent on each enabled spoke.
For the optional [DevEx rollout](devex-team/README.md#roll-out-staging),
Platform syncs Teams Bootstrap and DevEx Bootstrap on the hub under
`platform-admin`. BU1 manages the workload catalogue and team Applications
on Staging through the spoke agent.

## Validation status

Live validation of this public revision is pending. Use the
[fresh-test checklist](workshop/README.md#fresh-test-checklist) to verify
Staging, optional Prod and cleanup. Test a pushed revision. Hub Argo CD
cannot see unpushed local edits.
