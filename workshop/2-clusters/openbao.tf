# Only the local k3d workshop provisions OpenBao. GitOps installs ESO.
locals {
  openbao_script    = abspath("${path.module}/k3d-openbao.sh")
  openbao_chart_dir = "${path.module}/openbao/chart"
  openbao_hub_ns    = "hga-hub-agent"
  secret_store      = try(local.values.secret_store, "fleet-secrets")
}

resource "terraform_data" "openbao_tls" {
  count = local.is_hub ? 1 : 0
  triggers_replace = [
    terraform_data.hub_cluster[0].id,
    filesha256(local.openbao_script),
  ]

  provisioner "local-exec" {
    command     = "\"${local.openbao_script}\" tls"
    working_dir = path.module
  }

  depends_on = [terraform_data.hub_cluster]
}

resource "helm_release" "openbao" {
  count            = local.is_hub ? 1 : 0
  name             = "openbao"
  chart            = local.openbao_chart_dir
  version          = yamldecode(file("${local.openbao_chart_dir}/Chart.yaml")).version
  namespace        = "openbao"
  create_namespace = true
  # Standalone OpenBao becomes Ready once openbao_init initializes and unseals it.
  wait   = false
  values = [file("${path.module}/openbao/values.yaml")]

  depends_on = [terraform_data.openbao_tls]
}

resource "terraform_data" "openbao_init" {
  count = local.is_hub ? 1 : 0
  triggers_replace = [
    terraform_data.hub_cluster[0].id,
    helm_release.openbao[0].version,
    local.stage1_state_path,
    filesha256(local.openbao_script),
    filesha256("${path.module}/openbao/values.yaml"),
  ]

  provisioner "local-exec" {
    command     = "\"${local.openbao_script}\" init && \"${local.openbao_script}\" seed \"$HGA_STAGE1_STATE_PATH\""
    working_dir = path.module
    environment = { HGA_STAGE1_STATE_PATH = local.stage1_state_path }
  }

  depends_on = [helm_release.openbao]
}

# Hub bootstrap starts GitOps. Wait for ESO before applying the store.
resource "terraform_data" "openbao_hub_store" {
  count = local.is_hub ? 1 : 0
  triggers_replace = [
    terraform_data.openbao_init[0].id,
    local.openbao_hub_ns,
    local.secret_store,
    filesha256(local.openbao_script),
    filesha256("${path.module}/openbao/stores/hub-cluster-store.yaml.tpl"),
  ]

  provisioner "local-exec" {
    command     = "\"${local.openbao_script}\" hub-store \"${local.openbao_hub_ns}\" \"$HGA_SECRET_STORE\""
    environment = { HGA_SECRET_STORE = local.secret_store }
    working_dir = path.module
  }

  depends_on = [helm_release.hub_bootstrap]
}

# The spoke can only receive ESO once the hub has its cluster connection.
# Retry the store independently so a slow Git sync never replaces the cluster.
resource "terraform_data" "spoke_eso_store" {
  count = local.is_spoke ? 1 : 0
  triggers_replace = [
    terraform_data.spoke_cluster[0].id,
    filesha256(local.openbao_script),
    filesha256("${path.module}/openbao/stores/spoke-jwt-store.yaml.tpl"),
  ]

  provisioner "local-exec" {
    command     = "\"${local.openbao_script}\" spoke-store \"${local.name}\""
    working_dir = path.module
  }
}
