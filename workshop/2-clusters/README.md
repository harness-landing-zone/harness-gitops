# Stage 2 · Hub and spokes

Complete [Stage 1](../1-harness-setup/README.md) first. Use the same account
and Bash session from the repository root. The hub reads Stage 1 outputs.
Each [cluster configuration](cluster-values/) has its own OpenTofu workspace.

**Start with a fresh lab.** If you have run this workshop before,
[tear it down](../README.md#teardown) first using its original checkout
and state.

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
release and its stores to the workshop. If you changed the Stage 1
organisation or project IDs, update the [Platform mapping](../../addons/control-plane/hub-cluster/gitops-helm/values.yaml)
in that revision too.

```bash
tofu -chdir=workshop/2-clusters init &&
  tofu -chdir=workshop/2-clusters workspace select -or-create hub &&
  tofu -chdir=workshop/2-clusters plan
```

**Review the hub plan before applying.** A new hub has 10 resources to add.
Check the workspace, target cluster and local chart paths. Stop if the plan
affects another environment. The apply command generates a new plan, so
review it again before confirming.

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

OpenTofu installs the account agent and Argo CD and retains the Helm release
for teardown. The `hub-cluster-agent` Application then keeps them at the
published revision. It syncs changes to the [runtime defaults](../../hub/account-agent.yaml)
and [Platform mapping](../../addons/control-plane/hub-cluster/gitops-helm/values.yaml)
automatically, with pruning and self-heal off.

Check that `hub-cluster-agent` is Synced and Healthy, the account agent stays
connected and `hub-admin` is Ready. This is the only hub mapping. It links
`platform-admin` to `gitops_reference/gitops_admin`.

```bash
kubectl --context "$hub" -n hga-hub-agent get applications hub-cluster-agent
kubectl --context "$hub" -n hga-hub-agent wait --for=condition=Ready \
  harnessgitopsprojectmappings.gitops.harness.io/hub-admin --timeout=5m
```

### If hub bootstrap times out

The OpenBao startup and ESO readiness steps have separate five-minute
deadlines. Set `OPENBAO_WAIT_TIMEOUT` in seconds before applying if image
pulls or Git reconciliation need longer. The same setting applies when you
add a spoke. Check the failed step first.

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

A new spoke has 3 resources to add. Review the plan before confirming.

The [workshop script](k3d-openbao.sh) sets up the CA, private TLS endpoint
and JWT role before writing the spoke connection at `clusters/$spoke`.
Registration lets the hub install spoke ESO. OpenTofu then waits for ESO,
applies the [namespaced store](openbao/stores/spoke-jwt-store.yaml.tpl) in
`hga-system` and checks readiness. These checks have a five-minute deadline.
Set `OPENBAO_WAIT_TIMEOUT` in seconds before applying if the spoke needs
longer. Keep port 30200 on the local Docker bridge. Do not publish it on the
host.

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

| Spoke | Infrastructure Applications | Team access Applications |
|---|---|---|
| Staging (six total) | `spoke-staging-hga-controller`, `spoke-staging-external-secrets`, `spoke-staging-harness-key`, `spoke-staging-agent-staging` | `spoke-staging-teams-bootstrap`, `spoke-staging-devex-bootstrap` |
| Activated Prod (four total) | `spoke-prod-hga-controller`, `spoke-prod-external-secrets`, `spoke-prod-harness-key`, `spoke-prod-agent-prod` | None |

All of them use the `platform-admin` project and sync automatically. Check
that each one becomes Synced and Healthy. The team access Applications start
before the agent is ready, so their first attempts can fail. They retry for
several minutes. Wait for the retries before you investigate.

Check the spoke without printing any Secret values. The Harness key and agent
can take a few minutes to appear, so the commands wait for them.

```bash
kubectl --context "$context" -n hga-system get configmap openbao-demo-ca
kubectl --context "$context" -n hga-system wait --for=create \
  externalsecret/harness-api-key-bu1 --timeout=5m
kubectl --context "$context" -n hga-system wait --for=condition=Ready \
  secretstore/hga-harness-key-bu1 externalsecret/harness-api-key-bu1 --timeout=5m
kubectl --context "$context" -n hga-system get secret harness-api-key-bu1
kubectl --context "$context" -n workload-agent wait --for=create \
  "harnessgitopsagents.gitops.harness.io/$spoke" --timeout=5m
kubectl --context "$context" -n workload-agent wait --for=condition=Healthy \
  "harnessgitopsagents.gitops.harness.io/$spoke" --timeout=10m
kubectl --context "$context" -n workload-agent get pods,secrets
kubectl --context "$context" auth can-i create clusterrolebindings \
  --as=system:serviceaccount:workload-agent:gitops-agent
```

Look for the spoke's own `<spoke>-token` Secret and ready agent and Argo CD
pods in `workload-agent`. The permission check should answer `no` (exit 1).
Check the agent is connected in Harness under `bu1` as `spoke_staging` or
`spoke_prod`. If the Harness key is missing, check the store conditions, CA and
spoke JWT role. Never substitute the hub account key.

### Check Staging bootstrap access

In Harness, open **GitOps Reference Architecture → GitOps Admin → Applications**.
Confirm Teams Bootstrap and DevEx Bootstrap use the hub agent and target `spoke-staging`.
Review the resource trees with Platform access. A user with only BU1 project
permissions should have no access to these hub Applications. Check inherited
roles if access differs.

The rollout then continues on the spoke until Hello is running.
[Check the Staging rollout](../../devex-team/README.md#roll-out-staging). If the
spoke's `devex-admin` mapping does not become Ready, confirm that BU1 contains
the `bu1gitopsadmin` project created by default in [Stage 1](../1-harness-setup/README.md).

[Check your installation](../README.md#check-your-installation). When you
finish the workshop, follow the [teardown guide](../README.md#teardown).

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
Secret can outlive its source.

```bash
for ctx in k3d-hga-hub k3d-hga-spoke-staging; do
  kubectl --context "$ctx" get externalsecrets -A \
    -o 'custom-columns=NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,REASON:.status.conditions[?(@.type=="Ready")].reason,REFRESHED:.status.refreshTime'
done
```

`REFRESHED` should be later than the recovery. An ExternalSecret can show
`SecretSyncedError` until its next refresh, which runs every minute. If the
error stays, check the store conditions. Keep the cluster ExternalSecrets in
place to preserve the hub's access.
