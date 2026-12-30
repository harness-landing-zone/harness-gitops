# Apply the hub workspace before spoke-* workspaces.
locals {
  values_file              = "${path.module}/cluster-values/${terraform.workspace}.yaml"
  values                   = fileexists(local.values_file) ? yamldecode(file(local.values_file)) : {}
  name                     = terraform.workspace
  is_hub                   = local.name == "hub" && try(local.values.role, "") == "hub"
  is_spoke                 = startswith(local.name, "spoke-") && fileexists(local.values_file) && try(local.values.role, "") == "spoke"
  spoke_placement          = try(local.values.agent_placement, "spoke")
  spoke_bu                 = try(local.values.bu, "")
  spoke_api_key_namespace  = try(local.values.api_key_namespace, "hga-system")
  spoke_wait_for_eso_store = try(local.values.wait_for_eso_store, false)
  script                   = abspath("${path.module}/k3d.sh")
  openbao_script           = abspath("${path.module}/k3d-openbao.sh")
  stage1_state_path        = abspath(pathexpand(coalesce(var.stage1_state_path, "${path.module}/../1-harness-setup/terraform.tfstate")))
}

variable "stage1_state_path" {
  description = "Optional path to the existing Stage 1 default workspace's local state. Stage 2 reads it without changing it."
  type        = string
  default     = null
  nullable    = true
}

resource "terraform_data" "values" {
  lifecycle {
    precondition {
      condition     = local.is_hub || local.is_spoke
      error_message = "Select workspace 'hub' or any 'spoke-*' workspace with a matching cluster-values/<workspace>.yaml file."
    }
    precondition {
      condition     = !local.is_hub || contains(["central", "agent"], local.api_key_ownership)
      error_message = "Set api_key_ownership in cluster-values/hub.yaml to 'central' (hga-system) or 'agent' (@agent)."
    }
    precondition {
      condition     = !local.is_hub || local.account_id != ""
      error_message = "Stage 1 state must expose output 'account_id'. Re-apply workshop/1-harness-setup first."
    }
    precondition {
      condition     = !local.is_hub || can(regex("^[a-z0-9]+$", local.env))
      error_message = "The Stage 1 environment_id must be lowercase letters and digits."
    }
    precondition {
      condition     = !local.is_hub || can(regex("^https://[a-zA-Z0-9.-]+/[a-zA-Z0-9_./-]+$", local.repo_url))
      error_message = "Set repo_url in cluster-values/hub.yaml to an HTTPS Git URL without credentials."
    }
    precondition {
      condition     = !local.is_spoke || contains(["spoke", "hub"], local.spoke_placement)
      error_message = "Set agent_placement in cluster-values/<spoke>.yaml to 'spoke' or 'hub'."
    }
    precondition {
      condition     = !local.is_spoke || can(regex("^[a-z][a-z0-9]*(_[a-z0-9]+)*$", local.spoke_bu))
      error_message = "Set bu in cluster-values/<spoke>.yaml to a valid Harness org identifier (lowercase letters, digits, underscores)."
    }
  }
}

resource "terraform_data" "hub_cluster" {
  count = local.is_hub ? 1 : 0
  input = {
    name   = local.name
    script = local.script
  }

  provisioner "local-exec" {
    command = "\"${self.input.script}\" hub"
  }

  provisioner "local-exec" {
    when    = destroy
    command = "\"${self.input.script}\" down ${self.input.name}"
  }

  depends_on = [terraform_data.values]
}

resource "terraform_data" "spoke_cluster" {
  count = local.is_spoke ? 1 : 0
  input = {
    name   = local.name
    script = local.script
  }

  provisioner "local-exec" {
    command = "\"${self.input.script}\" spoke ${self.input.name}"
  }

  provisioner "local-exec" {
    when    = destroy
    command = "\"${self.input.script}\" down ${self.input.name}"
  }

  depends_on = [terraform_data.values]
}

# For active spoke-hosted clusters, wait for spoke ESO CRDs (installed by hub
# Argo CD) and apply the local OpenBao SecretStore on the spoke. Skipped for
# inactive spokes (wait_for_eso_store: false) and hub-hosted spokes.
resource "terraform_data" "spoke_eso_store" {
  count = local.is_spoke && local.spoke_placement == "spoke" && local.spoke_wait_for_eso_store ? 1 : 0

  triggers_replace = [
    terraform_data.spoke_cluster[0].id,
    local.spoke_bu,
    local.spoke_api_key_namespace,
    filesha256(local.openbao_script),
    filesha256("${path.module}/openbao/stores/spoke-jwt-store.yaml.tpl"),
  ]

  provisioner "local-exec" {
    command     = "\"${local.openbao_script}\" spoke-store \"${local.name}\" \"${local.spoke_bu}\" \"${local.spoke_api_key_namespace}\""
    working_dir = path.module
  }

  depends_on = [terraform_data.spoke_cluster]
}

data "terraform_remote_state" "setup" {
  count   = local.is_hub ? 1 : 0
  backend = "local"
  config = {
    path = local.stage1_state_path
  }
}
