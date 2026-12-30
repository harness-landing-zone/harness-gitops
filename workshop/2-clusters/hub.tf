# Provision the local k3d hub:
#   1. OpenBao (standalone TLS with proper SANs, pre-seeded before GitOps starts)
#   2. Account-level Harness GitOps agent + controller (hga-system / hga-hub-agent)
#   3. Hub bootstrap (hub-cluster Secret + root ApplicationSet)
#   4. Hub ESO ClusterSecretStore (fleet-secrets) pointing at local OpenBao
locals {
  setup                = one(data.terraform_remote_state.setup[*].outputs)
  api_key_ownership    = try(local.values.api_key_ownership, "central")
  hub_namespace        = "hga-hub-agent"
  hub_project          = "platform-admin"
  secret_store         = try(local.values.secret_store, "fleet-secrets")
  env                  = try(local.setup.environment_id, "")
  agent_name           = "hga-${local.env}-hub"
  agent_id             = "hga_${local.env}_hub"
  token_secret         = "hga-${local.env}-hub-token"
  revision             = try(local.values.revision, "main")
  repo_url             = try(local.values.repo_url, "https://github.com/harness-landing-zone/harness-gitops.git")
  gitops_server_host   = try(local.setup.gitops_server_host, "https://app.harness.io/prod1/gitops")
  agent_http_target    = try(local.setup.agent_http_target, "https://app.harness.io/gitops")
  openbao_chart_dir    = "${path.module}/openbao/chart"
  controller_chart_dir = "${path.module}/../../charts/harness-gitops-agent-controller"
  agent_chart_dir      = "${path.module}/../../charts/gitops-helm"
  hub_dir              = "${path.module}/../../hub"
  bootstrap_chart_dir  = "${path.module}/../../charts/hub-bootstrap"
}

# --- 1. Local OpenBao (k3d-only stand-in for AWS SM / GCP SM / Vault) ---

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

# --- 2. Account-level Harness GitOps Agent & Controller ---

resource "helm_release" "controller" {
  count            = local.is_hub ? 1 : 0
  name             = "hga-controller"
  chart            = local.controller_chart_dir
  version          = yamldecode(file("${local.controller_chart_dir}/Chart.yaml")).version
  namespace        = "hga-system"
  create_namespace = true
  wait             = true
  values = [
    file("${local.hub_dir}/controller.yaml"),
    yamlencode({
      manager = {
        apiKeySecretNamespace = local.api_key_ownership == "agent" ? "@agent" : ""
      }
    })
  ]

  depends_on = [terraform_data.openbao_init]
}

resource "helm_release" "agent" {
  count            = local.is_hub ? 1 : 0
  name             = "hga-hub-agent"
  chart            = local.agent_chart_dir
  version          = yamldecode(file("${local.agent_chart_dir}/Chart.yaml")).version
  namespace        = local.hub_namespace
  create_namespace = true
  # The agent needs the credentials and project that hub_bootstrap installs.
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
        appProject           = local.hub_project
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
        kubectl --kubeconfig "$HOME/.kube/config" --context k3d-hga-hub -n "${local.hub_namespace}" "$@"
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

# --- 3. Hub Bootstrap (hub-cluster Secret + root ApplicationSet) ---

resource "helm_release" "hub_bootstrap" {
  count     = local.is_hub ? 1 : 0
  name      = "hga-hub-bootstrap"
  chart     = local.bootstrap_chart_dir
  version   = yamldecode(file("${local.bootstrap_chart_dir}/Chart.yaml")).version
  namespace = local.hub_namespace
  wait      = true
  timeout   = 300

  values = [
    file("${local.hub_dir}/bootstrap.yaml"),
    yamlencode({
      apiKeySecret = {
        namespace = local.api_key_ownership == "agent" ? local.hub_namespace : "hga-system"
      }
      hubCluster = {
        labels = { environment = local.env }
        annotations = {
          repo_url           = local.repo_url
          repo_revision      = local.revision
          secret_store       = local.secret_store
          harness_account_id = data.harness_platform_current_account.this[0].account_id
          gitops_server_host = local.gitops_server_host
          agent_http_target  = local.agent_http_target
        }
      }
      rootAppSet = {
        enabled        = true
        name           = "fleet-bootstrap"
        path           = "bootstrap"
        project        = local.hub_project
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

# --- 4. Hub ESO ClusterSecretStore (local OpenBao stand-in for AWS/GCP SM) ---

resource "terraform_data" "openbao_hub_store" {
  count = local.is_hub ? 1 : 0
  triggers_replace = [
    terraform_data.openbao_init[0].id,
    local.hub_namespace,
    local.secret_store,
    filesha256(local.openbao_script),
    filesha256("${path.module}/openbao/stores/hub-cluster-store.yaml.tpl"),
  ]

  provisioner "local-exec" {
    command     = "\"${local.openbao_script}\" hub-store \"${local.hub_namespace}\" \"${local.secret_store}\""
    working_dir = path.module
  }

  depends_on = [helm_release.hub_bootstrap]
}
