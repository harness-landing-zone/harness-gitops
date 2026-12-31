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
environment would change. For the default setup, expect 16 resources to add
and the following.

| Scope | What to check |
|---|---|
| Account | Platform organization `gitops_reference`, admin project `gitops_admin` and controller identity `hga_controller` |
| Organization | **Business Unit 1** (`bu1`), controller identity `hga_controller_bu1` and three projects listed below |

| BU1 project | Identifier | Staging AppProject |
|---|---|---|
| Team A | `team_a` | `team-a` |
| Team B | `team_b` | `team-b` |
| BU1 GitOps Admin | `bu1gitopsadmin` | `devex-admin` |

Stage 1 creates all three projects by default. The [Staging rollout](../../devex-team/README.md#roll-out-staging)
creates their mappings on the spoke. The hub uses only
`gitops_reference/gitops_admin`.

If you override `business_units`, supply the complete map. Match the project
IDs in the [team list](../../devex-team/bootstrap/teams-bootstrap/staging-cluster.yaml)
and [spoke settings](../../fleet-registration/spoke-bootstrap/workloads/spoke-staging/values.yaml).

```bash
tofu -chdir=workshop/1-harness-setup apply
```

Confirm the controller identities and projects in Harness.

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

Verify that all three BU1 projects exist. The Staging rollout maps to them.
If another team already manages `bu1gitopsadmin` outside this state, omit
it from your `business_units` override before running Stage 1 again. Keep
all projects managed by this state in the map. Stop if the plan would
recreate an existing project or remove one you intend to keep.

If the state is outside `workshop/1-harness-setup/terraform.tfstate`, export
`TF_VAR_stage1_state_path` with its absolute path in this shell. Keep the
original state and ownership. Select the public Git repository in Stage 2.

Continue with [Stage 2](../2-clusters/README.md). Keep state, saved plans,
local inputs and credentials private throughout the workshop.
