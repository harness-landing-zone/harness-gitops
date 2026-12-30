# Stage 1 · Harness identities

Start with the [workshop prerequisites](../README.md#before-you-start). Run
these commands from the repository root in a fresh checkout. Use a dedicated
non-production Harness account with GitOps enabled. Setup needs permission to
manage organizations, projects, roles, role assignments, service accounts,
API keys, and tokens.

## Set Harness credentials (Stage 1 only)

In Bash, export your account ID and personal access token (PAT). Stage 1 reads
`account_id` directly from the Harness provider — no `TF_VAR_*` or
`terraform.tfvars` file is needed. Stage 2 reads `account_id` from Stage 1's
state and does not need your PAT.

```bash
{
  set +x
  printf 'Harness account ID: '
  IFS= read -r HARNESS_ACCOUNT_ID
  printf 'Harness PAT: '
  IFS= read -rs HARNESS_PLATFORM_API_KEY
  printf '\n'
  export HARNESS_ACCOUNT_ID HARNESS_PLATFORM_API_KEY
  unset TF_WORKSPACE
}
```

## Configure values

Review [values.yaml](values.yaml) (or pass `-var values_file=my-values.yaml`).
All organization IDs, project IDs, the hub `environment`, and Harness SaaS
endpoints live in that single YAML file.

For the defaults in [values.yaml](values.yaml), expect:

| Scope | What is created |
|---|---|
| Account | Platform organization `gitops_reference`, project `gitops_admin`, and controller identity `hga_controller` |
| Organization (`bu1`) | **Business Unit 1** (`bu1`), projects `bu1gitopsadmin`, `team_a`, `team_b`, and org controller identity `hga_controller_bu1` |

## Apply Stage 1

If reusing a compatible setup, [skip to state reuse](#reuse-an-existing-setup).

```bash
tofu -chdir=workshop/1-harness-setup init &&
  tofu -chdir=workshop/1-harness-setup workspace select default &&
  tofu -chdir=workshop/1-harness-setup plan
```

Review the plan, then apply:

```bash
tofu -chdir=workshop/1-harness-setup apply
```

Stage 2 consumes [outputs.tf](outputs.tf) from the default workspace's local
state: `account_id`, `environment_id`, `org_id`, `project_id`,
`gitops_server_host`, `agent_http_target`, `controller_token` (account scope),
and `tenant_controller_tokens` (seeded for every configured business unit by
[k3d-openbao.sh](../2-clusters/k3d-openbao.sh)).

## Reuse an existing setup

Stage 2 reads the existing default workspace state without changing it. Use
only a dedicated test setup for this Harness account and never point the
workshop at production state.

If the state is outside `workshop/1-harness-setup/terraform.tfstate`, export
`TF_VAR_stage1_state_path` with its absolute path before running Stage 2.

Continue with [Stage 2](../2-clusters/README.md). Keep state, saved plans,
and credentials private throughout the workshop.
