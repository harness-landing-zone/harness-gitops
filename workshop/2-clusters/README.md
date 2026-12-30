# Stage 2 · Hub and spokes

Complete [Stage 1](../1-harness-setup/README.md) first. Use the same account
and Bash session from the repository root. The hub reads Stage 1 outputs.
Each [cluster configuration](cluster-values/) has its own OpenTofu workspace.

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
Confirm the checkout and Git revision both include the
[vendored charts](../../docs/architecture.md#chart-versions).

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

[hub.tf](hub.tf) installs local OpenBao first (standalone in-memory with a
locally generated SAN TLS certificate), seeds all Stage 1 tenant controller keys
at `orgs/<tenant>/harness`, then installs the controller, the account-level
GitOps agent with Argo CD, and the hub bootstrap resources. Once hub External
Secrets Operator installs its CRDs, `k3d-openbao.sh hub-store` creates the
`fleet-secrets` `ClusterSecretStore`. OpenBao lives strictly inside
`workshop/2-clusters/openbao/` as a local k3d stand-in for AWS Secrets Manager,
GCP Secret Manager, or Vault.

Seeding stops if Stage 1 `tenant_controller_tokens` is missing, empty, or of the
wrong type, and refuses to overwrite a different existing key in OpenBao. Check
the account and state path before retrying. Keep key values out of logs.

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
are Synced at the intended Git revision. A fresh hub has no member
Applications until Platform activates a member file.

### Review the hub agent and project access

OpenTofu installs the account agent and Argo CD once. Platform reviews
two manual Applications from the [hub catalog](../../bootstrap/cluster-addons.yaml).

| Application | What to review |
|---|---|
| `hub-cluster-agent` | [Account runtime and Platform mapping](../../hub/account-agent.yaml), including the existing token reference. |
| `hub-cluster-bu1-bootstrap-project` | [ApplicationSet-only permissions](../../fleet/bootstrap-projects/bu1.yaml) for the optional Staging rollout. |

Review the runtime first with pruning off. Confirm the account agent is
connected and the Platform mapping is Ready. The new bootstrap project
needs no tenant administrative mapping. Stage 1 still provisions
`bu1gitopsadmin`. Review [existing owners](../../docs/architecture.md#migration)
before switching a previously used hub.

### If hub bootstrap times out

Check the Applications before retrying. A timeout while waiting for OpenBao
may be the first error OpenTofu reports even when Argo CD failed earlier.

```bash
kubectl --context k3d-hga-hub -n hga-hub-agent get applications \
  -o 'custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,PATHS:.spec.sources[*].path,ERROR:.status.conditions[*].message'
```

- **Startup RPC refusal.** On the first run, `fleet-bootstrap` recovered
  after the Argo CD repo-server initially refused a connection. Check the
  current sync status before acting on an old error.
- **Add-on TLS failure.** A separate certificate error fetching public Helm
  indexes prevented ESO from being created. A synced root alone cannot confirm
  the add-ons are running. If Argo CD still requests an index, verify the pushed
  revision and look for `charts/external-secrets` in the source paths. Keep TLS
  verification enabled.

## Add and verify a spoke

First [enable Staging](../README.md#optional-staging) in the published revision. For [optional Prod](../README.md#optional-prod),
change the first line to `spoke=spoke-prod` after enabling the member.

```bash
spoke=spoke-staging
context="k3d-hga-$spoke"
tofu -chdir=workshop/2-clusters workspace select -or-create "$spoke" &&
  tofu -chdir=workshop/2-clusters plan &&
  tofu -chdir=workshop/2-clusters apply
```

For `agent_placement: spoke` clusters, [k3d-openbao.sh](k3d-openbao.sh) sets up
the CA, private TLS endpoint (NodePort `30200` on the local Docker bridge), JWT
role and connection at `clusters/$spoke`. After registration, OpenTofu waits
for spoke ESO and creates the `SecretStore` when `wait_for_eso_store: true`. For `agent_placement: hub` clusters,
spoke OpenBao JWT setup is skipped and only `clusters/$spoke` is stored on the
hub. See [hub-hosted agents](../../docs/architecture.md#hub-hosted-tenant-agents)
for the separate tenant stores, registration labels and scoped identity.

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

| Spoke | Automatic infrastructure Applications | Manual Applications |
|---|---|---|
| Staging | `spoke-staging-hga-controller`, `spoke-staging-external-secrets`, `spoke-staging-org-key`, `spoke-staging-agent-staging` | `spoke-staging-workload-access-eso`, `spoke-staging-workload-access`, `spoke-staging-tenancy`, `spoke-staging-devex-bootstrap` |
| Prod | `spoke-prod-hga-controller`, `spoke-prod-external-secrets`, `spoke-prod-org-key`, `spoke-prod-agent-prod` | None |

Verify the four automatic Applications are Synced. The Staging DevEx
bootstrap needs its dedicated project before it can sync. Platform reviews
the manual Applications during the optional rollout.

Check the spoke without printing any Secret values.

```bash
kubectl --context "$context" -n hga-system get configmap openbao-demo-ca
kubectl --context "$context" -n hga-system wait --for=condition=Ready \
  secretstore/hga-org-key-bu1 externalsecret/harness-api-key-bu1 --timeout=5m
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
`spoke_prod`. If the org key is missing, check the store conditions, CA and
spoke JWT role. Never substitute the hub account key.

### Check Staging bootstrap access

Verify that only Platform can change the hub's bootstrap Applications.
For the [DevEx rollout](../../devex-team/README.md#roll-out-staging),
review the bootstrap project, workload ESO, access, tenancy and DevEx
templates in that order. Keep pruning off.

Return to the [fresh-test checklist](../README.md#fresh-test-checklist)
or [teardown](../README.md#teardown).

## After an OpenBao restart

Workshop OpenBao is an in-memory development store. A restart loses its
entries, authentication configuration and generated CA. Existing Secrets
can outlive their source, so check ESO readiness again after restoring it.
With the original Stage 1 state and only the workshop clusters present, run
the following from the repository root.

```bash
(
  cd workshop/2-clusters &&
    ./k3d-openbao.sh init &&
    ./k3d-openbao.sh seed "${TF_VAR_stage1_state_path:-../1-harness-setup/terraform.tfstate}" &&
    ./k3d-openbao.sh hub-store hga-hub-agent fleet-secrets &&
    ./k3d.sh register
)
```

For each enabled spoke-hosted cluster, recreate its store after registration.
For example, run `./workshop/2-clusters/k3d-openbao.sh spoke-store spoke-staging bu1`
from the repository root for Staging. Repeat the hub and spoke verification commands. Leave the cluster
ExternalSecrets in place to preserve the hub's access.
