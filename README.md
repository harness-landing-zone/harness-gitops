# Harness GitOps for Platform Engineering

The workshop starts with a **hub only**. Platform Engineering provisions Harness
identities and the k3d hub with OpenTofu. Argo CD reads the published branch to
manage the fleet. Both Staging and Prod are opt-in examples.

[Architecture](docs/architecture.md) · [Run the workshop](workshop/README.md) · [Team delivery](devex-team/README.md)

![Spoke-hosted registration after Platform enables the examples](docs/diagrams/platform.svg)

## Where to make a change

| Task | File |
|---|---|
| Enable hub components | [Hub bootstrap](bootstrap/cluster-addons.yaml) |
| Review the hub agent and project mapping | [Account agent](hub/account-agent.yaml) |
| Change a reusable component definition | [Chart presets](charts/application-sets/values/) |
| Approve cluster registration | [Fleet members](fleet/members/) |
| Configure spoke components | [Member bootstrap](fleet/bootstrap/fleet-member-bootstrap.yaml) |
| Configure the two scoped ESO controllers | [Spoke ESO values](fleet/external-secrets/) |
| Register tenant runtimes | [Agent records](fleet/agents/) and [Harness key selection](charts/application-sets/README.md#harness-key) |
| Approve team projects and namespaces | [Agent tenancy](fleet/tenancy/) |
| Connect one agent to multiple spokes | [Hub-hosted tenant agents](docs/architecture.md#hub-hosted-tenant-agents) |
| Add an application to an approved destination | [DevEx workload records](devex-team/workloads/) |

## Validation status

The bundled walkthrough covers the account hub and optional spoke-hosted
agents. Hub-hosted tenancy has been rendered offline with multiple destinations.
Live credential delivery, reconciliation and recovery still need validation. Check the [migration notes](docs/architecture.md#migration)
before switching an existing hub to this branch. Argo CD reads published Git
content. Local edits alone do not change a running cluster.
