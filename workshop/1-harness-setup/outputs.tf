# Consumed by ../2-clusters from this folder's local state.

output "account_id" {
  description = "Harness account identifier resolved from the provider."
  value       = local.account_id
}

output "environment_id" {
  value = local.environment
}

output "org_id" {
  value = harness_platform_organization.platform.id
}

output "project_id" {
  value = harness_platform_project.platform.id
}

output "gitops_server_host" {
  value = local.gitops_server_host
}

output "agent_http_target" {
  value = local.agent_http_target
}

output "controller_token" {
  description = "Account-scoped controller API key (Secret harness-api-key-secret)."
  value       = harness_platform_token.controller["account"].value
  sensitive   = true
}

output "tenant_controller_tokens" {
  description = "Each business unit's org-scoped controller API key, keyed by org identifier."
  value       = { for bu, _ in local.business_units : bu => harness_platform_token.controller[bu].value }
  sensitive   = true
}
