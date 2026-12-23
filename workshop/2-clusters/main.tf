# Apply the hub workspace before spoke-staging and spoke-prod.
locals {
  values_file       = "${path.module}/cluster-values/${terraform.workspace}.yaml"
  values            = fileexists(local.values_file) ? yamldecode(file(local.values_file)) : {}
  name              = terraform.workspace
  is_hub            = local.name == "hub" && try(local.values.role, "") == "hub"
  is_spoke          = contains(["spoke-staging", "spoke-prod"], local.name) && try(local.values.role, "") == "spoke"
  script            = abspath("${path.module}/k3d.sh")
  stage1_state_path = abspath(pathexpand(coalesce(var.stage1_state_path, "${path.module}/../1-harness-setup/terraform.tfstate")))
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
      error_message = "Select hub, spoke-staging, or spoke-prod with its matching cluster-values file."
    }
    precondition {
      condition     = !local.is_hub || can(regex("^[a-z0-9]+$", local.env))
      error_message = "The Stage 1 environment_id must be lowercase letters and digits."
    }
    precondition {
      condition     = !local.is_hub || can(regex("^https://github\\.com/[A-Za-z0-9-]+/harness-gitops\\.git$", local.repo_url))
      error_message = "Set the hub repo_url to the public harness-gitops repository or a public fork over HTTPS."
    }
    precondition {
      condition     = !local.is_spoke || try(local.values.bu == "bu1", false)
      error_message = "The Staging and Prod workshop spokes use the Stage 1 bu1 controller key."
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

data "terraform_remote_state" "setup" {
  count   = local.is_hub ? 1 : 0
  backend = "local"
  config = {
    path = local.stage1_state_path
  }
}

data "harness_platform_current_account" "this" {
  count = local.is_hub ? 1 : 0
}
