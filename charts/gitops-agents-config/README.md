# GitOps agent configuration

Platform uses this chart to manage business-unit access on an existing hub agent.
Each entry in `projectMappings` creates a scoped Argo CD AppProject and a
Harness project mapping with the same name. The chart creates the AppProject
first. The agent runtime keeps its original Platform Admin mapping.

## Configure an agent

1. Create one file per agent under
   `addons/control-plane/<hub>/gitops-agents-config/<agent-folder>/values.yaml`.
   Start from the [account agent example](../../addons/control-plane/hub-cluster/gitops-agents-config/account-agent/values.yaml).
   Keep the folder name stable because it forms part of the Application name.
2. Set `agentRef.name` to the existing HarnessGitopsAgent resource name and
   `agentRef.namespace` to its Kubernetes namespace. Use the resource name
   shown by Kubernetes, which can differ from the Harness identifier.
3. Add a mapping for each business unit. Use an existing Harness organisation
   and project. Give each AppProject a unique name in that namespace.
   The chart uses the hub's Git repository and the resource types needed
   by Teams Bootstrap and DevEx Bootstrap.
4. Review the generated Application in Platform Admin. For the example,
   sync `hub-cluster-account-agent-config` with pruning off. Check that the
   mapping reports `Ready=True` and verify the target project in Harness.

For another spoke in the same business unit, extend the existing entry's
`destinations` with the spoke name and approved namespaces. Register the
spoke separately. Assigning an Application to the project and granting
Harness users permission to view or sync it are separate decisions.

## Preview the example locally

From the repository root, run

```sh
helm template account-agent-config charts/gitops-agents-config \
  --namespace hga-hub-agent \
  --set-string repoURL=https://github.com/harness-landing-zone/harness-gitops.git \
  -f addons/control-plane/hub-cluster/gitops-agents-config/account-agent/values.yaml
```

Expect one AppProject and one HarnessGitopsProjectMapping for BU1. The chart
leaves the agent, Argo CD runtime and workload namespaces unchanged.
