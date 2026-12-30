terraform {
  required_version = ">= 1.5"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
  }
}

# This workspace's cluster, as k3d.sh merges it into ~/.kube/config.
provider "helm" {
  kubernetes = {
    config_path    = pathexpand("~/.kube/config")
    config_context = "k3d-hga-${local.name}"
  }
}
