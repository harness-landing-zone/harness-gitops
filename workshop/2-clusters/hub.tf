# Install the local controller and account agent charts before the hub bootstrap.
locals {
  setup                = one(data.terraform_remote_state.setup[*].outputs)
  env                  = try(local.setup.environment_id, "")
  agent_name           = "hga-${local.env}-hub"
  agent_id             = "hga_${local.env}_hub"
  token_secret         = "hga-${local.env}-hub-token"
  revision             = try(local.values.revision, "main")
  repo_url             = try(local.values.repo_url, "https://github.com/harness-landing-zone/harness-gitops.git")
  gitops_server_host   = try(local.setup.gitops_server_host, "https://app.harness.io/prod1/gitops")
  agent_http_target    = try(local.setup.agent_http_target, "https://app.harness.io/gitops")
  controller_chart_dir = "${path.module}/../../charts/harness-gitops-agent-controller"
  agent_chart_dir      = "${path.module}/../../charts/gitops-helm"
  hub_dir              = "${path.module}/../../hub"
  bootstrap_chart_dir  = "${path.module}/../../charts/hub-bootstrap"
}

resource "helm_release" "controller" {
  count            = local.is_hub ? 1 : 0
  name             = "hga-controller"
  chart            = local.controller_chart_dir
  version          = yamldecode(file("${local.controller_chart_dir}/Chart.yaml")).version
  namespace        = "hga-system"
  create_namespace = true
  wait             = true
  values           = [file("${local.hub_dir}/controller.yaml")]

  depends_on = [terraform_data.hub_cluster]
}

resource "helm_release" "agent" {
  count            = local.is_hub ? 1 : 0
  name             = "hga-hub-agent"
  chart            = local.agent_chart_dir
  version          = yamldecode(file("${local.agent_chart_dir}/Chart.yaml")).version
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

  # Seed the runtime once. Cluster Add-ons manages upgrades from Git.
  # OpenTofu keeps the original release for explicit workshop teardown.
  lifecycle {
    ignore_changes = all
  }

  depends_on = [helm_release.controller]
}

resource "terraform_data" "bootstrap_crds" {
  count            = local.is_hub ? 1 : 0
  triggers_replace = [terraform_data.hub_cluster[0].id, helm_release.agent[0].chart, helm_release.agent[0].version]

  provisioner "local-exec" {
    command = <<-SH
      set -e
      hub_kubectl() {
        kubectl --kubeconfig "$HOME/.kube/config" --context k3d-hga-hub -n hga-hub-agent "$@"
      }
      hub_kubectl wait --for=condition=Established --timeout=180s \
        crd/appprojects.argoproj.io crd/applications.argoproj.io crd/applicationsets.argoproj.io ||
        { echo 'Hub bootstrap blocked: Argo CD CRDs are not Established.' >&2; exit 1; }
      hub_kubectl rollout status deployment/argocd-repo-server --timeout=180s ||
        { echo 'Hub bootstrap blocked: deployment/argocd-repo-server did not finish its readiness rollout.' >&2; exit 1; }
      hub_kubectl wait --for=create --timeout=30s endpointslices.discovery.k8s.io \
        -l kubernetes.io/service-name=argocd-repo-server &&
      hub_kubectl wait --for='jsonpath={.endpoints[?(@.conditions.ready==true)].addresses[0]}' --timeout=30s \
        endpointslices.discovery.k8s.io -l kubernetes.io/service-name=argocd-repo-server ||
        { echo 'Hub bootstrap blocked: service/argocd-repo-server has no Ready endpoint.' >&2; exit 1; }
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
