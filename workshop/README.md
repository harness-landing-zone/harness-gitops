# Platform workshop

Bring up a k3d hub and a Staging spoke. Confirm that the spoke's agent is
healthy in Kubernetes and connected in Harness before adding optional Prod.
Both spokes use the Harness organization **Business Unit 1** (identifier `bu1`).

[View the Staging first workflow and architecture](../docs/diagrams/platform.svg)

## Before you start

- Use a disposable Docker environment and a non-production Harness SaaS
  account with GitOps enabled. The hub receives cluster-admin access to each
  workshop spoke. The name Prod is only a workshop label.
- Install Git, Bash, OpenTofu 1.5 or newer, Docker, k3d, kubectl, Helm,
  jq and Ruby with OpenSSL. Run commands from the repository root in the same Bash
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
- To activate Prod later, use a public branch you control. For a fork,
  set `repo_url` in that same hub file to
  `https://github.com/<owner>/harness-gitops.git`. Stage 2 defaults to
  `harness-landing-zone/harness-gitops`. Protect the selected branch like
  administrative access to the workshop clusters.
- Keep state, plans, kubeconfigs and credentials out of Git and test reports.
  A fresh install requires unused cluster and agent names. Do not reuse an
  existing deployment's resources for this test.

## Run in order

1. [Stage 1 · Harness identities](1-harness-setup/README.md) creates or reuses
   the account and BU1 controller identities.
2. [Stage 2 · Hub and Staging](2-clusters/README.md) sets up the local
   network, hub and secret store, then adds Staging. Stop at each check
   until it passes.
3. Optionally enable Prod below and repeat the spoke checks.
4. Record the results, then [tear down](#teardown) only what you created.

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

## Fresh-test checklist

A clean install of this public revision, both spokes together, restart
recovery and teardown remain unverified. Record **pass**, **fail**, **blocked** or **skipped** per
row, with the Git commit, workspace, context and non-secret observations.

| Check | Expected evidence |
|---|---|
| Hub | Account agent healthy in Kubernetes and connected in Harness. Bootstrap and add-ons synced at the intended revisions. `hub-openbao` Ready. |
| Staging | Hub cluster Secret present, spoke Applications synced, org key ready, `spoke_staging` healthy and connected in BU1. |
| Isolation | Separate controller and runtime namespaces. No controller API key in `workload-agent`. The runtime cannot create cluster role bindings. |
| Optional Prod | Without activation, no Prod member Application. After activation, independent cluster Secret and runtime token, both agents healthy. |
| Recovery | After a planned restart in the disposable lab, [restore OpenBao](2-clusters/README.md#after-an-openbao-restart) and repeat the checks. |
| Cleanup | Workshop registrations gone from Harness, k3d clusters removed and any reused Stage 1 resources preserved. |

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
enabled, then repeat with `spoke-staging`.

```bash
spoke=spoke-staging
kubectl --context "k3d-hga-$spoke" -n workload-agent delete \
  "harnessgitopsagents.gitops.harness.io/$spoke" --wait=true --timeout=5m
```

Confirm the corresponding BU1 registration is gone from Harness before
destroying that workspace.

```bash
tofu -chdir=workshop/2-clusters workspace select "$spoke" &&
  tofu -chdir=workshop/2-clusters plan -destroy &&
  tofu -chdir=workshop/2-clusters destroy
```

### Remove the hub

After offboarding the spokes, remove the workshop's hub mappings before
deleting the account agent. The optional BU1 mapping comes from the
[account agent configuration](../addons/control-plane/hub-cluster/gitops-agents-config/account-agent/values.yaml).
Keep the controller running. These commands assume the default `test` environment.

```bash
kubectl --context k3d-hga-hub -n hga-hub-agent delete \
  harnessgitopsprojectmappings.gitops.harness.io/bu1-admin --ignore-not-found --wait=true --timeout=5m &&
kubectl --context k3d-hga-hub -n hga-hub-agent delete \
  harnessgitopsprojectmappings.gitops.harness.io/hub-admin --wait=true --timeout=5m &&
  kubectl --context k3d-hga-hub -n hga-hub-agent delete \
    harnessgitopsagents.gitops.harness.io/hga-test-hub --wait=true --timeout=5m
```

Confirm the mapping and account agent are gone in Harness before destroying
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
