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

Check `revision` and the optional `repo_url` in [hub.yaml](cluster-values/hub.yaml)
against the public repository and branch or commit you pushed. Review
each plan before confirming the apply.

```bash
tofu -chdir=workshop/2-clusters init &&
  tofu -chdir=workshop/2-clusters workspace select -or-create hub &&
  tofu -chdir=workshop/2-clusters plan &&
  tofu -chdir=workshop/2-clusters apply
```

[hub.tf](hub.tf) installs the controller, the account agent with Argo CD and
the hub bootstrap resources. The workshop configures the CA and Kubernetes
authentication for the `hub-secret-store` role at `hub-eso`.

The seed step writes only the BU1 key to `orgs/bu1/harness` as `api_key`.
A matching value is safe to reuse. Seeding stops if the Stage 1 entry is
missing, empty or of the wrong type. It also refuses to overwrite a different
key in OpenBao. Check the account and state path before retrying. Keep key
values out of logs.

```bash
hub=k3d-hga-hub
kubectl --context "$hub" -n hga-hub-agent wait --for=condition=Healthy \
  harnessgitopsagents.gitops.harness.io/hga-test-hub --timeout=10m
kubectl --context "$hub" -n hga-hub-agent get applications \
  -o 'custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,GIT:.status.sync.revision,REVISIONS:.status.sync.revisions'
kubectl --context "$hub" wait --for=condition=Ready \
  clustersecretstore/hub-openbao --timeout=5m
```

Expect `fleet-bootstrap`, `addons-hub-cluster`, `fleet-registration`,
`hub-cluster-external-secrets` and `hub-cluster-openbao` to sync. Check
`hga_test_hub` is connected at account scope in Harness. A
`member-spoke-staging` Application can appear before its connection is
available. Wait for the store to be Ready before provisioning Staging.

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
Keep port 30200 on the local Docker bridge.

Check the hub first. If a resource has not appeared yet, check the parent
Application and its revision, then retry. A successful ApplicationSet with no
matching files can generate zero Applications.

```bash
kubectl --context "$hub" -n hga-hub-agent wait --for=condition=Ready \
  "externalsecret/$spoke" --timeout=5m
kubectl --context "$hub" -n hga-hub-agent get secret "$spoke" -L fleet_member,tenant,environment
kubectl --context "$hub" -n hga-hub-agent get applications -l "cluster=$spoke"
```

Expect `member-<spoke>` and `<spoke>-bootstrap` on the hub. For Staging the
four Applications targeting the spoke are `spoke-staging-hga-controller`,
`spoke-staging-external-secrets`, `spoke-staging-org-key` and
`spoke-staging-agent-staging`. Check all four are synced. Then check the
spoke without printing any Secret values.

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
    ./k3d-openbao.sh hub &&
    ./k3d-openbao.sh seed "${TF_VAR_stage1_state_path:-../1-harness-setup/terraform.tfstate}" &&
    ./k3d.sh register
)
```

Repeat the hub and spoke verification commands. Leave the cluster
ExternalSecrets in place to preserve the hub's access.
