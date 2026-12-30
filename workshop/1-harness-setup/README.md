# Stage 1 · Harness identities

Start with the [workshop prerequisites](../README.md#before-you-start). Run
these commands from the repository root in a fresh checkout. Use a dedicated
non-production Harness account with GitOps enabled. Setup needs permission to
manage organizations, projects, roles, role assignments, service accounts,
API keys and tokens.

## Set the account for both stages

In Bash, enter the account ID and personal access token (PAT) at the prompts.
The PAT is for provisioning. The controllers use their own service accounts.

```bash
{
  set +x
  printf 'Harness account ID: '
  IFS= read -r HARNESS_ACCOUNT_ID
  printf 'Harness PAT: '
  IFS= read -rs HARNESS_PLATFORM_API_KEY
  printf '\n'
  export HARNESS_ACCOUNT_ID HARNESS_PLATFORM_API_KEY
  export TF_VAR_account_id="$HARNESS_ACCOUNT_ID"
  unset TF_WORKSPACE
}
```

## New setup

If reusing a compatible setup, [skip to state reuse](#reuse-an-existing-setup).
For a new setup, the exported account ID supplies the required OpenTofu
input. If using a local [terraform.tfvars](terraform.tfvars.example) file,
confirm its `account_id` matches. File values take precedence.

```bash
tofu -chdir=workshop/1-harness-setup init &&
  tofu -chdir=workshop/1-harness-setup workspace select default &&
  tofu -chdir=workshop/1-harness-setup plan
```

Review the plan. Stop if names collide with existing resources or a shared
environment would change. For the default setup, expect the following.

| Scope | What to check |
|---|---|
| Account | Platform organization `gitops_reference`, admin project `gitops_admin` and controller identity `hga_controller` |
| Organization | **Business Unit 1** (identifier `bu1`), its configured projects and controller identity `hga_controller_bu1` |

```bash
tofu -chdir=workshop/1-harness-setup apply
```

Confirm the identities in Harness. The default BU1 projects are `team_a`
and `team_b`. For the optional DevEx rollout, create or verify
`bu1gitopsadmin` in BU1 before syncing DevEx Bootstrap. Only the spoke's
`devex-admin` mapping needs it.

Stage 2 uses the [outputs](outputs.tf)
from the default workspace's local state. The hub controller uses
`controller_token` at account scope. The [seed script](../2-clusters/k3d-openbao.sh)
selects only `tenant_controller_tokens["bu1"]` for OpenBao and skips other
organizations. Both spoke controllers use this one BU1 credential.

## Reuse an existing setup

Stage 2 reads the existing default workspace state without changing it.
Use only a dedicated test setup for this Harness account. Confirm the BU1
identity exists and the agent names are free. Seeding requires a nonempty
string at `tenant_controller_tokens["bu1"]`. Never point the workshop at
production state.

If the state is outside `workshop/1-harness-setup/terraform.tfstate`, export
`TF_VAR_stage1_state_path` with its absolute path in this shell. Keep the
original state and ownership. Select the public Git repository in Stage 2.

Continue with [Stage 2](../2-clusters/README.md). Keep state, saved plans,
local inputs and credentials private throughout the workshop.
