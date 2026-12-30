# Stage 2 · Hub and spokes

Complete [Stage 1](../1-harness-setup/README.md) first. Use the same account
and Bash session from the repository root. The hub reads Stage 1 outputs.
Each [cluster configuration](cluster-values/) has its own OpenTofu workspace.

**Start with a fresh lab.** If an older Argo CD Application manages OpenBao,
[tear down the old workshop](../README.md#teardown) using its original
checkout and state first. The old ApplicationSets can keep reconciling
after removal from Git. Running both owners can overwrite the same resources.

## Prepare the local network

Check for existing clusters and networks. Stop if `hga-hub`, `hga-spoke-staging`
or `hga-spoke-prod` belongs to another setup. k3d merges contexts into the
default kubeconfig. All checks below specify the target context explicitly.

```bash
unset TF_WORKSPACE
export KUBECONFIG="$HOME/.kube/config"
k3d cluster list
docker network inspect $(docker network ls -q) \
  --format '{{.Name}} {{.Driver}} internal={{.Internal}} {{range .IPAM.Config}}{{.Subnet}} {{end}}'
```

The cluster script pins container addresses. Use a dedicated `hga` bridge with
an explicit subnet and outbound access. Check host and VPN routes and avoid
Docker, pod and service ranges. If the bridge is absent and the example
subnet is free, create it.

```bash
docker network create --driver bridge --subnet 172.30.80.0/24 hga
```

Check the local tools, memory allocation and bridge before provisioning.

```bash
./workshop/2-clusters/k3d.sh preflight
```

## Create and verify the hub

Check `revision` and the optional `repo_url` in [hub.yaml](cluster-values/hub.yaml).
For a fork, [check the DevEx URL and revision too](../README.md#configure-a-fork).
The default is `main`. Confirm that the published revision includes this
change and the [vendored charts](../../docs/architecture.md#chart-versions).
The local checkout installs OpenBao. The Git revision must leave that
release and its stores to the workshop.

```bash
tofu -chdir=workshop/2-clusters init &&
  tofu -chdir=workshop/2-clusters workspace select -or-create hub &&
  tofu -chdir=workshop/2-clusters plan
```

**Review the hub plan before applying.** Check the workspace, target cluster
and local chart paths. Stop if the plan affects another environment. The
apply command generates a new plan, so review it again before confirming.

```bash
tofu -chdir=workshop/2-clusters workspace select hub &&
  tofu -chdir=workshop/2-clusters apply
```

1. [openbao.tf](openbao.tf) creates a local CA and a certificate for the
   service and Docker bridge names. OpenTofu installs the [vendored chart](openbao/chart/)
   on `hga-hub`, initializes and unseals OpenBao, then seeds the BU1 key.
2. [hub.tf](hub.tf) installs the controller, account agent with Argo CD and
   hub bootstrap. GitOps installs External Secrets Operator (ESO).
3. The [workshop helper](k3d-openbao.sh) waits for the store CRD, ESO
   deployments and webhook. It creates the [hub store](openbao/stores/hub-cluster-store.yaml.tpl)
   and waits for `Ready=True`. Only `hga-hub-agent` can use this store, and
   its role reads only `clusters/*`.

The seed step writes only the BU1 key to `orgs/bu1/harness` as `api_key`.
A matching value is safe to reuse. Seeding stops if the Stage 1 entry is
missing, empty or of the wrong type. It also refuses to overwrite a different
key in OpenBao. Check the account and state path before retrying. Keep key
values out of logs.

### Check readiness before Staging

```bash
hub=k3d-hga-hub
kubectl --context "$hub" -n hga-hub-agent wait --for=condition=Healthy \
  harnessgitopsagents.gitops.harness.io/hga-test-hub --timeout=10m
kubectl --context "$hub" -n hga-hub-agent get applications \
  -o 'custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,GIT:.status.sync.revision,REVISIONS:.status.sync.revisions'
kubectl --context "$hub" -n external-secrets wait --for=condition=Available \
  deployment -l app.kubernetes.io/name=external-secrets --timeout=5m
kubectl --context "$hub" -n openbao wait --for=condition=Ready pod/openbao-0 --timeout=5m
kubectl --context "$hub" wait --for=condition=Ready \
  clustersecretstore/fleet-secrets --timeout=5m
```

Proceed only after the hub apply succeeds, all waits pass and Harness shows
`hga_test_hub` connected at account scope. Check that `fleet-bootstrap`,
`addons-hub-cluster`, `fleet-registration` and `hub-cluster-external-secrets`
are Synced at the intended Git revision. OpenBao runs as a workshop Helm
release. It should have no Argo CD Application.
`member-spoke-staging` can wait for the connection until Staging exists.

### Review the hub agent and project access

OpenTofu installs the account agent and Argo CD once and keeps the Helm
release for workshop teardown. Platform manages subsequent changes through
two manual Applications under Platform Admin.

| Application | What to review |
|---|---|
| `hub-cluster-agent` | [Runtime defaults](../../hub/account-agent.yaml), the existing token reference and the [Platform mapping](../../addons/control-plane/hub-cluster/gitops-helm/values.yaml). Confirm the organisation and project IDs match Stage 1. |
| `hub-cluster-account-agent-config` | The [BU1 AppProject and mapping](../../addons/control-plane/hub-cluster/gitops-agents-config/account-agent/values.yaml). Check the agent name, namespace and approved spoke destinations. |

For a new hub, review and sync the runtime first with pruning off. Confirm
the agent is connected and the Platform mapping is Ready. The example
uses the default `test` environment. If you chose another environment,
update `agentRef.name` to match the installed account agent.

Create or verify the `bu1gitopsadmin` Harness project in `bu1` before
syncing the configuration Application. Stage 1 creates only the two team
projects by default. Review the [configuration chart](../../charts/gitops-agents-config/README.md),
sync without pruning and check that the BU1 mapping reports `Ready=True`.
For spokes registered with `tenant: bu1`, [Fleet Member Bootstrap](../../fleet-registration/bootstrap/fleet-member-bootstrap.yaml)
assigns Teams Bootstrap and DevEx Bootstrap to the hub's `bu1-admin` AppProject.
Both sync manually. The parent, controller, agent, External Secrets and
Harness key stay in `platform-admin`.

The workshop also uses `bu1gitopsadmin` for the spoke's `devex-admin`
mapping. Review the [shared project limitation](../../docs/architecture.md#platform-and-devex-access)
before granting any project-wide access.

If another Application already owns either resource, stop before syncing.
Transfer tracking ownership after verifying the previous source no longer
renders those resources. Keep both objects intact during the handoff.

### If hub bootstrap times out

The OpenBao startup and ESO readiness steps have separate five-minute
deadlines. Set `OPENBAO_WAIT_TIMEOUT` in seconds before applying if image
pulls or Git reconciliation need longer. Check the failed step first.

```bash
kubectl --context k3d-hga-hub -n hga-hub-agent get applications \
  -o 'custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,PATHS:.spec.sources[*].path,ERROR:.status.conditions[*].message'
```

- If OpenBao fails during initialization, check the `openbao-0` pod and
  events in `openbao`. GitOps starts only after OpenBao is seeded.
- If ESO is missing, check the pushed revision and the
  `hub-cluster-external-secrets` Application. It should use
  `charts/external-secrets`. Check webhook readiness and store conditions
  before retrying. Keep TLS verification enabled.
- Once the cause is resolved, review the plan and reapply the same
  workspace if OpenTofu exited with an error. A failed store wait can
  retry independently of cluster creation.

## Add and verify a spoke

Set `spoke=spoke-staging` for the first run. For [optional Prod](../README.md#optional-prod),
change the first line to `spoke=spoke-prod` after enabling the member.

```bash
spoke=spoke-staging
context="k3d-hga-$spoke"
tofu -chdir=workshop/2-clusters workspace select -or-create "$spoke" &&
  tofu -chdir=workshop/2-clusters plan &&
  tofu -chdir=workshop/2-clusters apply
```

The [workshop script](k3d-openbao.sh) sets up the CA, private TLS endpoint
and JWT role before writing the spoke connection at `clusters/$spoke`.
Registration lets the hub install spoke ESO. OpenTofu then waits for ESO,
applies the [namespaced store](openbao/stores/spoke-jwt-store.yaml.tpl) in
`hga-system` and checks readiness. Keep port 30200 on the local Docker
bridge. Do not publish it on the host.

Check the hub first. If a resource has not appeared yet, check the parent
Application and its revision, then retry. A successful ApplicationSet with no
matching files can generate zero Applications.

```bash
kubectl --context "$hub" -n hga-hub-agent wait --for=condition=Ready \
  "externalsecret/$spoke" --timeout=5m
kubectl --context "$hub" -n hga-hub-agent get secret "$spoke" -L fleet_member,tenant,environment
kubectl --context "$hub" -n hga-hub-agent get applications -l "cluster=$spoke"
```

Exclude `member-<spoke>` and `<spoke>-bootstrap` from the counts below.
Both target the hub. After the cluster Secret registers the spoke, check
the Applications targeting it on the hub.

| Spoke | Four automatic Applications in `platform-admin` | Manual Applications in `bu1-admin` |
|---|---|---|
| Staging (six total) | `spoke-staging-hga-controller`, `spoke-staging-external-secrets`, `spoke-staging-harness-key`, `spoke-staging-agent-staging` | `spoke-staging-teams-bootstrap`, `spoke-staging-devex-bootstrap` |
| Activated Prod (four total) | `spoke-prod-hga-controller`, `spoke-prod-external-secrets`, `spoke-prod-harness-key`, `spoke-prod-agent-prod` | None |

Check that all four automatic Applications are Synced. For Staging, verify
that the two manual Applications exist in the expected project. Their sync
status depends on live resources. Leave them for the optional rollout.

Check the spoke without printing any Secret values.

```bash
kubectl --context "$context" -n hga-system get configmap openbao-demo-ca
kubectl --context "$context" -n hga-system wait --for=condition=Ready \
  secretstore/hga-harness-key-bu1 externalsecret/harness-api-key-bu1 --timeout=5m
kubectl --context "$context" -n hga-system get secret harness-api-key-bu1
kubectl --context "$context" -n workload-agent get pods,secrets
kubectl --context "$context" -n workload-agent wait --for=condition=Healthy \
  "harnessgitopsagents.gitops.harness.io/$spoke" --timeout=10m
kubectl --context "$context" auth can-i create clusterrolebindings \
  --as=system:serviceaccount:workload-agent:gitops-agent
```

Look for the spoke's own `<spoke>-token` Secret and ready agent and Argo CD
pods in `workload-agent`. The permission check should answer `no` (exit 1).
Check the agent is connected in Harness under `bu1` as `spoke_staging` or
`spoke_prod`. If the Harness key is missing, check the store conditions, CA and
spoke JWT role. Never substitute the hub account key.

### Check Staging bootstrap access

Once Staging is registered, open **Business Unit 1 → GitOps Admin → Applications**
with a Project Viewer account. Check both manual hub Applications. Verify
that resource trees are visible and that sync, edit and delete are unavailable.
Check for inherited permissions if any of those actions are available.

For the optional [DevEx rollout](../../devex-team/README.md#roll-out-staging),
Platform syncs Teams Bootstrap first, verifies its mappings and destination,
then syncs DevEx Bootstrap. Keep pruning off for both.

Return to the [fresh-test checklist](../README.md#fresh-test-checklist)
or [teardown](../README.md#teardown).

## After an OpenBao restart

The OpenBao server keeps its records, policies and auth mounts in memory.
A restart loses them. The TLS Secret and CA ConfigMap remain in the k3d
hub. With the original Stage 1 state and only the workshop clusters present,
run the following from the repository root. If you set `secret_store` in
`hub.yaml`, substitute that name for `fleet-secrets`.

```bash
(
  cd workshop/2-clusters &&
    ./k3d-openbao.sh init &&
    ./k3d-openbao.sh seed "${TF_VAR_stage1_state_path:-../1-harness-setup/terraform.tfstate}" &&
    ./k3d-openbao.sh hub-store hga-hub-agent fleet-secrets &&
    ./k3d.sh register
)
```

Registration restores the JWT roles, connection records and stores for
existing workshop spokes. Repeat the hub and spoke checks. Verify each
ExternalSecret refreshed after recovery because an existing Kubernetes
Secret can outlive its source. Keep the cluster ExternalSecrets in place
to preserve the hub's access.
