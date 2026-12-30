# Platform workshop

Start with the k3d hub. Both spoke memberships are disabled. Staging is
the first optional spoke. Prod is a second test cluster in the same Harness
organization, **Business Unit 1** (`bu1`).

[View the cluster and agent registration workflow](../docs/diagrams/platform.svg)

## Before you start

- Use a disposable Docker environment and a non-production Harness SaaS
  account with GitOps enabled. The hub receives cluster-admin access to each
  workshop spoke. The name Prod is only a workshop label.
- Install Git, Bash, a [currently supported stable OpenTofu release](https://opentofu.org/docs/intro/install/),
  Docker, k3d, kubectl 1.33 or newer, Helm, jq and Ruby with OpenSSL.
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
- To activate a spoke later, use a public branch you control. Protect the
  platform branch like administrative access to the workshop clusters.
- Keep state, plans, kubeconfigs and credentials out of Git and test reports.
  A fresh install requires unused cluster and agent names. Do not reuse an
  existing deployment's resources for this test.

### Configure a fork

Set `repo_url` and `revision` in [hub.yaml](2-clusters/cluster-values/hub.yaml)
to a published branch or commit. If you change the Platform organization or
project in [Stage 1](1-harness-setup/values.yaml), match those IDs in
[the hub mapping](../hub/account-agent.yaml) before a manual agent upgrade.
Before enabling Staging, review the repository
in the [Platform bootstrap project](../fleet/bootstrap-projects/bu1.yaml)
and the DevEx URL and revision in the [Staging settings](../fleet/tenancy/spoke-staging/spoke-staging.yaml).
The Staging record shares its repository URL across the team projects.
Pinning the hub alone does not pin a separately selected DevEx revision.

## Run in order

1. [Stage 1](1-harness-setup/README.md) creates or reuses Harness identities.
2. [Stage 2](2-clusters/README.md) sets up the hub and secret store. Stop after
   the hub checks for a hub-only test.
3. Optionally activate Staging below, then follow the [DevEx rollout](../devex-team/README.md#roll-out-staging).
4. Record results and [tear down](#teardown) only what this run created.

## Optional Staging

Copy [spoke-staging.yaml.example](../fleet/members/spoke-staging.yaml.example)
to `spoke-staging.yaml` in the same directory on your test branch.
Check the tenant, placement and environment against the
[workspace](2-clusters/cluster-values/spoke-staging.yaml). Review and publish
the member before running [spoke provisioning](2-clusters/README.md#add-and-verify-a-spoke).
The workspace waits for ESO on the spoke, which depends on Git membership.
When using a pinned hub commit, update the pin to include the member first.

## Optional Prod

The [Prod member](../fleet/members/spoke-prod.yaml.example)
ends in `.yaml.example`. Fleet Members selects only files ending in `.yaml`.
The cluster workspace and agent values alone cannot activate it.

1. On your public branch, copy `spoke-prod.yaml.example` to `spoke-prod.yaml`
   in the same directory. Review and push that change. Confirm the hub follows
   the updated branch. If pinned to a commit, update the hub revision to the
   pushed commit and review the hub plan before applying it.
2. Repeat [add and verify a spoke](2-clusters/README.md#add-and-verify-a-spoke)
   with `spoke=spoke-prod`. First set `wait_for_eso_store: true` in the
   [Prod settings](2-clusters/cluster-values/spoke-prod.yaml). Expect `spoke-prod-agent-prod` and `spoke_prod`.
3. Verify Staging still reports healthy. Removing the Prod file later will
   not clean up a running agent.

## Fresh-test checklist

A clean install of this public revision, both spokes together, restart
recovery and teardown remain unverified. Record **pass**, **fail**, **blocked** or **skipped** per
row, with the Git commit, workspace, context and non-secret observations.

| Check | Expected evidence |
|---|---|
| Hub | Account agent healthy in Kubernetes and connected in Harness. Bootstrap and add-ons synced at the intended revisions. `fleet-secrets` store Ready. |
| Staging | Hub cluster Secret present, four infrastructure Applications synced, four manual Applications visible, org key ready, `spoke_staging` healthy and connected in BU1. |
| Isolation | Separate controller and runtime namespaces. No controller API key in `workload-agent`. The runtime cannot create cluster role bindings. |
| Optional Prod | Without activation, no Prod member Application. After activation, independent cluster Secret and runtime token, both agents healthy. |
| Recovery | After a planned restart in the disposable lab, [restore OpenBao](2-clusters/README.md#after-an-openbao-restart) and repeat the checks. |
| Cleanup | Confirm each workshop-owned mapping and agent is gone from Harness, k3d clusters are removed and reused resources are preserved. |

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
| Spoke tenancy | `team-a` | `team_a` |
| Spoke tenancy | `team-b` | `team_b` |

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

After offboarding the spokes, verify the account agent's mappings in Harness
and Kubernetes. Keep the controller running. This example assumes a fresh
`test` environment with only the `hub-admin` mapping. If other mappings exist,
review their ownership and [migration status](../docs/architecture.md#migration)
before proceeding. Pause the hub Application controller as above if still running.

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
the hub.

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
