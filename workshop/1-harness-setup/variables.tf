variable "account_id" {
  description = "Harness account id (same value as HARNESS_ACCOUNT_ID)."
  type        = string
}

variable "org_id" {
  description = "Identifier of the platform organization."
  type        = string
  default     = "gitops_reference"
}

variable "org_name" {
  description = "Display name of the platform organization."
  type        = string
  default     = "GitOps Reference Architecture"
}

variable "project_id" {
  description = "Identifier of the platform admin project mapped to the hub's platform-admin AppProject."
  type        = string
  default     = "gitops_admin"
}

variable "project_name" {
  description = "Display name of the admin project."
  type        = string
  default     = "GitOps Admin"
}

variable "business_units" {
  description = "Harness organizations keyed by tenant, with team and DevEx projects keyed by project ID. Match the tenant on the fleet member and the harnessProjectId values in the team list and spoke settings."
  type = map(object({
    name     = string
    projects = map(string)
  }))
  default = {
    bu1 = {
      name = "Business Unit 1"
      projects = {
        team_a         = "Team A"
        team_b         = "Team B"
        bu1gitopsadmin = "BU1 GitOps Admin"
      }
    }
  }

  validation {
    condition = alltrue(flatten([
      for bu, v in var.business_units : concat(
        [can(regex("^[a-z][a-z0-9_]*$", bu))],
        [for id, _ in v.projects : can(regex("^[a-z][a-z0-9_]*$", id))],
      )
    ]))
    error_message = "Tenant and project identifiers must start with a lowercase letter and use only lowercase letters, digits and underscores."
  }
}

variable "environment_id" {
  description = "Environment identifier; names the hub agent (hga-<id>-hub). Lowercase letters and digits only."
  type        = string
  default     = "test"
}

variable "github_org" {
  description = "GitHub owner used only for the Stage 1 repo_url output. Stage 2 reads repo_url from cluster-values/hub.yaml."
  type        = string
  default     = "harness-landing-zone"
}
