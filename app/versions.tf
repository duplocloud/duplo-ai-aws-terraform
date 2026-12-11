terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.73, < 7.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.12"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.23"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = var.deployment.region

  default_tags {
    tags = merge(var.common_tags, {
      "duplocloud:deployment" = var.deployment.name
      "duplocloud:managed-by" = "cloud-deployment-agent"
      # AWS Partner Revenue Measurement: attributes this infrastructure to DuploCloud.
      # Key suffix is DuploCloud's Partner Central AWS account ID; value is our product code.
      "aws-apn-id-128329325849" = "pc:5zoftfcthv6ktd7p523l4zrkl"
    })
  }
}

# Kubernetes access without an exec plugin: the endpoint and CA come from the platform root's state.
# The credentials come from the EKS auth API (kube_login = "eks_auth"), or, with kube_login =
# "kubeconfig", from the kubeconfig in KUBE_CONFIG_PATH: host and CA set here override its cluster, and
# its user supplies the credentials (a tokenFile the caller keeps fresh).
locals {
  kube_token = var.kube_login == "eks_auth" ? data.aws_eks_cluster_auth.this[0].token : null
}

provider "helm" {
  kubernetes {
    host                   = local.platform.cluster_endpoint
    cluster_ca_certificate = base64decode(local.platform.cluster_ca_certificate)
    token                  = local.kube_token
  }
}

provider "kubernetes" {
  host                   = local.platform.cluster_endpoint
  cluster_ca_certificate = base64decode(local.platform.cluster_ca_certificate)
  token                  = local.kube_token
}
