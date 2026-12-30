terraform {
  required_version = ">= 1.5"

  required_providers {
    harness = {
      source  = "harness/harness"
      version = "~> 0.47.0"
    }
  }
}

# Reads HARNESS_ACCOUNT_ID and HARNESS_PLATFORM_API_KEY from the environment.
provider "harness" {
  endpoint = "https://app.harness.io/gateway"
}

variable "values_file" {
  description = "Path to the YAML values file defining the platform org, business units, and endpoints."
  type        = string
  default     = "values.yaml"
}

data "harness_platform_current_account" "this" {}

locals {
  values             = yamldecode(file("${path.module}/${var.values_file}"))
  account_id         = data.harness_platform_current_account.this.account_id
  environment        = local.values.environment
  gitops_server_host = try(local.values.gitops_server_host, "https://app.harness.io/prod1/gitops")
  agent_http_target  = try(local.values.agent_http_target, "https://app.harness.io/gitops")

  platform       = local.values.platform
  controller_id  = try(local.platform.controller_id, "hga_controller")
  business_units = try(local.values.business_units, {})

  bu_projects = merge([
    for bu, cfg in local.business_units : {
      for id, name in try(cfg.projects, {}) : "${bu}/${id}" => {
        org  = bu
        id   = id
        name = name
      }
    }
  ]...)

  tags = ["purpose:reference-architecture"]
}

resource "terraform_data" "validate" {
  lifecycle {
    precondition {
      condition     = can(regex("^[a-z0-9]+$", local.environment))
      error_message = "values.environment must be lowercase letters and digits only."
    }
    precondition {
      condition = alltrue([
        can(regex("^[a-z][a-z0-9_]*$", local.platform.org.id)),
        can(regex("^[a-z][a-z0-9_]*$", local.platform.project.id)),
        can(regex("^[a-z][a-z0-9_]*$", local.controller_id)),
      ])
      error_message = "Platform org.id, project.id, and controller_id must start with a lowercase letter and use only lowercase letters, digits, and underscores."
    }
    precondition {
      condition = length(local.business_units) > 0 && alltrue(flatten([
        for bu, cfg in local.business_units : concat(
          [can(regex("^[a-z][a-z0-9_]*$", bu))],
          [for id, _ in try(cfg.projects, {}) : can(regex("^[a-z][a-z0-9_]*$", id))],
        )
      ]))
      error_message = "business_units must define at least one org, and all org/project IDs must start with a lowercase letter and use only lowercase letters, digits, and underscores."
    }
  }
}

# Platform organization and admin project (mapped to hub platform-admin AppProject).
resource "harness_platform_organization" "platform" {
  identifier = local.platform.org.id
  name       = local.platform.org.name
  tags       = local.tags

  depends_on = [terraform_data.validate]
}

resource "harness_platform_project" "platform" {
  identifier = local.platform.project.id
  name       = local.platform.project.name
  org_id     = harness_platform_organization.platform.id
  tags       = local.tags
}

# Business unit organizations and team projects.
resource "harness_platform_organization" "bu" {
  for_each   = local.business_units
  identifier = each.key
  name       = each.value.name
  tags       = local.tags

  depends_on = [terraform_data.validate]
}

resource "harness_platform_project" "team" {
  for_each   = local.bu_projects
  identifier = each.value.id
  name       = each.value.name
  org_id     = harness_platform_organization.bu[each.value.org].id
  tags       = local.tags
}
