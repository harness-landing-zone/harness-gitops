# Unified GitOps controller identities:
#   - "account": account-scoped service account for the hub controller
#   - "<bu>":    org-scoped service account per business unit for tenant controllers
locals {
  gitops_controller_permissions = [
    "gitops_agent_view",
    "gitops_agent_edit",
    "gitops_agent_delete",
    "gitops_argoproject_view",
    "gitops_argoproject_edit",
    "gitops_argoproject_delete",
  ]

  controller_identities = merge(
    {
      account = {
        identifier  = local.controller_id
        name        = "HGA Controller"
        org_id      = null
        scope_level = "account"
      }
    },
    {
      for bu, _ in local.business_units : bu => {
        identifier  = "hga_controller_${bu}"
        name        = "HGA Controller ${bu}"
        org_id      = harness_platform_organization.bu[bu].id
        scope_level = "organization"
      }
    }
  )
}

resource "harness_platform_roles" "controller" {
  for_each             = local.controller_identities
  identifier           = each.value.identifier
  name                 = each.value.name
  org_id               = each.value.org_id
  permissions          = local.gitops_controller_permissions
  allowed_scope_levels = [each.value.scope_level]

  depends_on = [terraform_data.validate]
}

resource "harness_platform_service_account" "controller" {
  for_each   = local.controller_identities
  identifier = each.value.identifier
  name       = each.value.name
  email      = "${each.value.identifier}@service.harness.io"
  account_id = local.account_id
  org_id     = each.value.org_id

  depends_on = [terraform_data.validate]
}

resource "harness_platform_role_assignments" "controller" {
  for_each                  = local.controller_identities
  org_id                    = each.value.org_id
  resource_group_identifier = "_all_resources_including_child_scopes"
  role_identifier           = harness_platform_roles.controller[each.key].id

  principal {
    identifier  = harness_platform_service_account.controller[each.key].id
    type        = "SERVICE_ACCOUNT"
    scope_level = each.value.scope_level
  }
}

resource "harness_platform_apikey" "controller" {
  for_each    = local.controller_identities
  identifier  = each.value.identifier
  name        = each.value.name
  account_id  = local.account_id
  org_id      = each.value.org_id
  parent_id   = harness_platform_service_account.controller[each.key].id
  apikey_type = "SERVICE_ACCOUNT"
}

resource "harness_platform_token" "controller" {
  for_each    = local.controller_identities
  identifier  = each.value.identifier
  name        = each.value.name
  account_id  = local.account_id
  org_id      = each.value.org_id
  parent_id   = harness_platform_service_account.controller[each.key].id
  apikey_id   = harness_platform_apikey.controller[each.key].id
  apikey_type = "SERVICE_ACCOUNT"
}
