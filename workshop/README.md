# Platform workshop

Bring up a k3d hub and a Staging spoke. Confirm that the spoke's agent is
healthy in Kubernetes and connected in Harness before adding optional Prod.
Both spokes use the Harness organisation **Business Unit 1** (identifier `bu1`).

[View the cluster and agent registration workflow](../docs/diagrams/platform.svg)

## Before you start

- Use a disposable Docker environment and a non-production Harness SaaS
  account with GitOps enabled. The hub receives cluster-admin access to each
  workshop spoke. The name Prod is only a workshop label.
- Install Git, Bash, a [currently supported stable OpenTofu release](https://opentofu.org/docs/intro/install/),
  Docker, k3d, kubectl 1.33 or newer, Helm, jq, the OpenSSL CLI and Ruby with OpenSSL.
  The scripts rely on the [1.33 fix for label selectors](https://github.com/kubernetes/kubernetes/blob/master/CHANGELOG/CHANGELOG-1.33.md)
  in `kubectl wait --for=create`.
  Run commands from the repository root in the same Bash
  session. Use a local Docker socket. The workshop recommends at least 8 GiB
  of Docker memory.
- Use a fresh checkout of a **pushed public revision**. Hub Argo CD fetches
  Git over HTTPS without credentials. Set `revision` in
  [hub.yaml](2-clusters/cluster-values/hub.yaml) to the published branch or
  commit containing these files. Check `git rev-parse HEAD` against the
  revision you intend to test. OpenTofu installs the hub charts from your
  checkout. Argo CD needs the [vendored charts](../docs/architecture.md#chart-versions)
  in the pushed revision. No public Helm index is required. Allow registry
  access for container images.
- To activate Prod later, use a public branch you control. Protect the
  platform branch like administrative access to the workshop clusters.
- Keep state, plans, kubeconfigs and credentials out of Git and test reports.
  A fresh install requires unused cluster and agent names. Do not reuse an
  existing deployment's resources for this test.

### Configure a fork

The workshop uses one public repository for both the platform charts and
the Developer Experience (DevEx) catalogue. Stage 1's `github_org` only
changes an output. Configure both sources before running Stage 2.

1. In the [Staging spoke settings](../fleet-registration/spoke-bootstrap/workloads/spoke-staging/values.yaml),
   set `devex.repository.url` to `https://github.com/<owner>/harness-gitops.git`
   and `devex.repository.revision` to the branch or commit containing your
   reviewed DevEx files. Publish these settings in the fleet revision.
2. In [hub.yaml](2-clusters/cluster-values/hub.yaml), set `repo_url` to that
   same fork URL and `revision` to the published fleet revision. The
   [hub project](../charts/hub-bootstrap/templates/root-appset.yaml)
   uses that URL as its Git source.

Use the same branch for the hub and DevEx when they share a repository.
Teams Bootstrap and the workload catalogue load Helm values from that
repository alongside the charts. Argo CD rejects the render if the two
revisions resolve to different commits, even when the files are identical.

## Run in order

1. [Stage 1 · Harness identities](1-harness-setup/README.md) creates or reuses
   the account and BU1 controller identities.
2. [Stage 2 · Hub and Staging](2-clusters/README.md) sets up the local
   network and provisions OpenBao on the hub before GitOps starts. It waits
   for ESO and the fleet store before you add Staging.
3. After Staging agent verification, you can follow the optional
   [DevEx rollout](../devex-team/README.md#roll-out-staging) for Hello.
   To test a second spoke, enable Prod below and repeat the spoke checks.
4. [Check your installation](#check-your-installation). When you finish the
   workshop, [tear down](#teardown) only what you created.

## Optional Prod

The [Prod member](../fleet-registration/fleet-members/hga-hub-agent/cluster-members/spoke-prod.yaml.example)
ends in `.yaml.example`. Fleet Members selects only files ending in `.yaml`.
The cluster workspace and agent values alone cannot activate it.

1. On your public branch, copy `spoke-prod.yaml.example` to `spoke-prod.yaml`
   in the same directory. Review and push that change. Confirm the hub follows
   the updated branch. If pinned to a commit, update the hub revision to the
   pushed commit and review the hub plan before applying it.
2. Repeat [add and verify a spoke](2-clusters/README.md#add-and-verify-a-spoke)
   with `spoke=spoke-prod`. Expect `spoke-prod-agent-prod` and `spoke_prod`.
3. Verify Staging still reports healthy. Removing the Prod file later will
   not clean up a running agent.

## Check your installation

Use these checks after setting up the hub and Staging. If you enabled
the Hello rollout or added Prod, check those components too.

| Component | Expected behaviour |
|---|---|
| Hub | Account agent healthy in Kubernetes and connected in Harness. Bootstrap and add-ons synced at the intended revisions. OpenTofu-managed OpenBao and `ClusterSecretStore/fleet-secrets` Ready. |
| Staging | Hub cluster Secret present, four infrastructure Applications synced, two manual bootstrap Applications in `platform-admin`, Harness key ready, `spoke_staging` healthy and connected in BU1. |
| Isolation | Separate controller and runtime namespaces. No controller API key in `workload-agent`. The runtime cannot create cluster role bindings. |
| Optional Hello rollout | Both bootstrap Applications sync under `platform-admin`. The spoke catalogue appears in `bu1/bu1gitopsadmin`. Hello is Ready in `team-a-staging` and its Service responds. Team B has no workload. |
| Optional Prod | Without activation, no Prod member Application. After activation, independent cluster Secret and runtime token, both agents healthy. |
| OpenBao recovery | If OpenBao restarts, [restore the workshop stores](2-clusters/README.md#after-an-openbao-restart). Confirm both stores are Ready and the ExternalSecrets refresh successfully. |
| After teardown | Workshop-owned mappings and agents are gone from Harness. The workshop k3d clusters are removed and reused resources are preserved. |

## Move existing bootstrap Applications to Platform

Skip this section on a fresh hub. Earlier versions mapped the hub into
BU1. The add-ons Application has pruning disabled, so deleting the chart
from Git can leave the old ApplicationSet and its resources on the hub.

1. Refresh `fleet-registration` and `addons-hub-cluster` at the published
   revision. Wait for `spoke-staging-bootstrap` to reconcile. Confirm both
   `spoke-staging-teams-bootstrap` and `spoke-staging-devex-bootstrap`
   now use `platform-admin`, still target Staging and appear under
   `gitops_reference/gitops_admin`. Keep pruning off.
2. Check that no hub Application or ApplicationSet template still selects
   `bu1-admin`. Verify the add-ons catalogue no longer renders the old
   `gitops-agents-config` ApplicationSet and its only child is
   `hub-cluster-account-agent-config`. Remove that ApplicationSet with
   `--cascade=orphan`, then remove the child Application without cascading
   to its resources. Stop if ownership or deletion finalizers are unclear.
3. Match the old hub mapping against Harness using the [ownership checks](#remove-the-spokes).
   Expect `account.hga_test_hub`, AppProject `bu1-admin`, target
   `bu1/bu1gitopsadmin` and `autoCreateServiceEnv: false`. Delete only the
   verified `bu1-admin` mapping in `hga-hub-agent` and let the controller
   deregister it. Confirm its mapping ID is gone in Harness before deleting
   the unused hub AppProject of the same name.
4. Verify the hub retains `hub-admin`. Keep the BU1 Harness project and
   the spoke's `devex-admin` and team mappings intact. Check the spoke
   Applications and Hello if already deployed.

## Teardown

Use the original checkout, state and account. Keep the controllers and their
credentials running until deregistration finishes. Review every destroy plan.
If a deletion stalls, inspect the resource conditions and Harness before
continuing. Never force-remove finalizers.

### Remove the spokes

If you created spokes, pause the hub Argo CD application controller so it
cannot recreate the agent during cleanup. Leave the Harness controllers up.

```bash
unset TF_WORKSPACE
kubectl --context k3d-hga-hub -n hga-hub-agent scale \
  statefulset/argocd-application-controller --replicas=0 &&
  kubectl --context k3d-hga-hub -n hga-hub-agent wait --for=delete \
    pod/argocd-application-controller-0 --timeout=2m
```

For each deployed spoke, set `spoke` explicitly. Start with `spoke-prod` if
enabled, then repeat with `spoke-staging`. Keep the spoke controller and
its BU1 key available. Inspect the agent and its referencing mappings.
Stop if either query fails.

```bash
spoke=spoke-staging
context="k3d-hga-$spoke"
set -o pipefail
kubectl --context "$context" -n workload-agent get \
  "harnessgitopsagents.gitops.harness.io/$spoke" -o json |
  jq '{name: .metadata.name, account: .spec.accountId, scope: .spec.scope,
       org: .spec.orgId, id: .status.agentIdentifier, ownership: .status.agentOwnership}'
kubectl --context "$context" -n workload-agent get \
  harnessgitopsprojectmappings.gitops.harness.io -o json |
  jq --arg spoke "$spoke" '.items[] | select(.spec.agentRef.name == $spoke) |
    {name: .metadata.name, spec: .spec, remote: .status.remote,
     ready: [.status.conditions[]? | select(.type == "Ready") | .status]}'
```

Verify the agent in the workshop account and BU1 in Harness. Expect
`spoke_staging` or `spoke_prod` at ORG scope. The default Prod example
and registration-only Staging have no spoke mappings. For Staging, check
which bootstrap Applications you actually synced.

| Staging rollout | Mapping name and AppProject | Harness project ID |
|---|---|---|
| Teams Bootstrap | `team-a` | `team_a` |
| Teams Bootstrap | `team-b` | `team_b` |
| DevEx Bootstrap | `devex-admin` | `bu1gitopsadmin` |

For each Ready mapping, match `status.remote.mappingId`, account, agent, organisation,
project, AppProject and `autoCreateServiceEnv: false` to the **existing**
Harness record. Only remove resources belonging to this run with confirmed
`Managed` ownership or explicit `Adopted` ownership approved for cleanup.
Stop on a pending operation, an unexpected or missing record, uncertain ownership, or an
`External` resource. Preserve external resources and resolve discrepancies
before deleting the agent or destroying the cluster.

Delete each verified Staging mapping individually. This example is for
`team-a` only. Repeat with the exact name of each remaining verified mapping.

```bash
mapping=team-a
[[ "$spoke" == spoke-staging && "$context" == k3d-hga-spoke-staging ]] &&
  kubectl --context "$context" -n workload-agent delete \
    "harnessgitopsprojectmappings.gitops.harness.io/$mapping" --wait=true --timeout=5m
```

After each deletion, confirm the CR is gone and the recorded mapping ID
is absent in Harness. Recheck both systems for any remaining mappings
for this agent, including when the initial Kubernetes list was empty.
Only when both are clear, delete the verified workshop agent.

```bash
kubectl --context "$context" -n workload-agent delete \
  "harnessgitopsagents.gitops.harness.io/$spoke" --wait=true --timeout=5m
```

Confirm the agent CR is gone and the BU1 registration and its mappings
are absent in Harness before destroying that workspace.

```bash
tofu -chdir=workshop/2-clusters workspace select "$spoke" &&
  tofu -chdir=workshop/2-clusters plan -destroy &&
  tofu -chdir=workshop/2-clusters destroy
```

### Remove the hub

After offboarding the spokes, keep the hub controller running. Apply the
same ownership and Harness identity checks to the hub agent and its
`hub-admin` mapping in `hga-hub-agent`. Expect `platform-admin` mapped to
`gitops_reference/gitops_admin`. Resolve any additional mappings before
continuing. These commands assume the default `test` environment.

```bash
kubectl --context k3d-hga-hub -n hga-hub-agent delete \
  harnessgitopsprojectmappings.gitops.harness.io/hub-admin --wait=true --timeout=5m
```

Confirm that no mapping remains for the hub agent in Kubernetes or Harness.

```bash
kubectl --context k3d-hga-hub -n hga-hub-agent delete \
  harnessgitopsagents.gitops.harness.io/hga-test-hub --wait=true --timeout=5m
```

Confirm the mappings and account agent are gone in Harness before destroying
the hub. OpenTofu uninstalls the OpenBao Helm release before removing the
k3d hub. Deleting the lab clusters removes the workshop TLS material and stores.

```bash
tofu -chdir=workshop/2-clusters workspace select hub &&
  tofu -chdir=workshop/2-clusters plan -destroy &&
  tofu -chdir=workshop/2-clusters destroy
k3d cluster list
docker network inspect hga --format 'attached={{len .Containers}}'
```

Run `docker network rm hga` only if this workshop created the network and
the count is zero.

### Remove a new Stage 1 setup

**Skip this step for reused state or shared identities.** For a fresh,
dedicated setup, remove its Harness resources last and verify their removal
in the test account.

```bash
unset TF_WORKSPACE
tofu -chdir=workshop/1-harness-setup workspace select default &&
  tofu -chdir=workshop/1-harness-setup plan -destroy &&
  tofu -chdir=workshop/1-harness-setup destroy
```
