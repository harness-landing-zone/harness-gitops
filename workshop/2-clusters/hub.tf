# Install the upstream controller and account agent before the local bootstrap.
locals {
  setup               = one(data.terraform_remote_state.setup[*].outputs)
  env                 = try(local.setup.environment_id, "")
  agent_name          = "hga-${local.env}-hub"
  agent_id            = "hga_${local.env}_hub"
  token_secret        = "hga-${local.env}-hub-token"
  revision            = try(local.values.revision, "main")
  repo_url            = try(local.values.repo_url, "https://github.com/harness-landing-zone/harness-gitops.git")
  gitops_server_host  = try(local.setup.gitops_server_host, "https://app.harness.io/prod1/gitops")
  agent_http_target   = try(local.setup.agent_http_target, "https://app.harness.io/gitops")
  harness_helm_repo   = "https://harness.github.io/gitops-helm"
  hub_dir             = "${path.module}/../../hub"
  bootstrap_chart_dir = "${path.module}/../../charts/hub-bootstrap"
}

resource "helm_release" "controller" {
  count            = local.is_hub ? 1 : 0
  name             = "hga-controller"
  repository       = local.harness_helm_repo
  chart            = "harness-gitops-agent-controller"
  version          = "0.1.1"
  namespace        = "hga-system"
  create_namespace = true
  wait             = true
  values           = [file("${local.hub_dir}/controller.yaml")]

  depends_on = [terraform_data.hub_cluster]
}

resource "helm_release" "agent" {
  count            = local.is_hub ? 1 : 0
  name             = "hga-hub-agent"
  repository       = local.harness_helm_repo
  chart            = "gitops-helm"
  version          = "1.3.0"
  namespace        = "hga-hub-agent"
  create_namespace = true
  # The agent needs the credentials and project that the bootstrap installs.
  wait = false

  values = [
    file("${local.hub_dir}/account-agent.yaml"),
    yamlencode({
      harnessAgent = {
        metadata = { name = local.agent_name }
        spec     = { name = local.agent_name, scope = "ACCOUNT", tokenSecretRef = local.token_secret }
      }
      projectMappings = [{
        name                 = "hub-admin"
        appProject           = "platform-admin"
        orgId                = local.setup.org_id
        projectId            = local.setup.project_id
        autoCreateServiceEnv = false
      }]
      harness = {
        gitopsServerHost = local.gitops_server_host
        configMap        = { http = { agentHttpTarget = local.agent_http_target } }
        identity = {
          accountIdentifier = data.harness_platform_current_account.this[0].account_id
          agentIdentifier   = local.agent_id
        }
      }
      agent = {
        harnessName     = local.agent_name
        existingSecrets = { agentToken = local.token_secret }
      }
    })
  ]

  depends_on = [helm_release.controller]
}

resource "terraform_data" "bootstrap_crds" {
  count            = local.is_hub ? 1 : 0
  triggers_replace = [terraform_data.hub_cluster[0].id, helm_release.agent[0].version]

  provisioner "local-exec" {
    command = <<-SH
      kubectl --kubeconfig "$HOME/.kube/config" --context k3d-hga-hub wait --for=condition=Established --timeout=180s \
        crd/appprojects.argoproj.io crd/applications.argoproj.io crd/applicationsets.argoproj.io
    SH
  }

  depends_on = [helm_release.agent]
}

resource "helm_release" "hub_bootstrap" {
  count     = local.is_hub ? 1 : 0
  name      = "hga-hub-bootstrap"
  chart     = local.bootstrap_chart_dir
  version   = yamldecode(file("${local.bootstrap_chart_dir}/Chart.yaml")).version
  namespace = "hga-hub-agent"
  wait      = true
  timeout   = 300

  values = [
    file("${local.hub_dir}/bootstrap.yaml"),
    yamlencode({
      hubCluster = {
        labels = { environment = local.env }
        annotations = {
          repo_url           = local.repo_url
          repo_revision      = local.revision
          harness_account_id = data.harness_platform_current_account.this[0].account_id
          gitops_server_host = local.gitops_server_host
          agent_http_target  = local.agent_http_target
        }
      }
      rootAppSet = {
        enabled        = true
        name           = "fleet-bootstrap"
        path           = "bootstrap"
        project        = "platform-admin"
        createProject  = true
        repoURL        = local.repo_url
        targetRevision = local.revision
      }
    })
  ]

  set_sensitive = [{
    name  = "apiKeySecret.value"
    value = local.setup.controller_token
    type  = "string"
  }]

  depends_on = [terraform_data.bootstrap_crds]
}

resource "terraform_data" "hub_openbao" {
  count = local.is_hub ? 1 : 0
  triggers_replace = [
    terraform_data.hub_cluster[0].id,
    local.repo_url,
    local.revision,
    local.stage1_state_path,
    filesha256("${path.module}/k3d-openbao.sh"),
  ]

  provisioner "local-exec" {
    command     = "./k3d-openbao.sh hub && ./k3d-openbao.sh seed \"$HGA_STAGE1_STATE_PATH\""
    working_dir = path.module
    environment = { HGA_STAGE1_STATE_PATH = local.stage1_state_path }
  }

  lifecycle {
    replace_triggered_by = [helm_release.hub_bootstrap]
  }

  depends_on = [helm_release.hub_bootstrap]
}
