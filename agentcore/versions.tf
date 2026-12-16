terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # modules/agentcore needs 6.68 or later (aws_bedrockagentcore_agent_runtime platform_version).
      version = "~> 6.68"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.23"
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

# Kubernetes access without an exec plugin, as in the app root: the endpoint and CA come from the
# platform root's state, the token from the EKS auth API.
provider "kubernetes" {
  host                   = local.platform.cluster_endpoint
  cluster_ca_certificate = base64decode(local.platform.cluster_ca_certificate)
  token                  = data.aws_eks_cluster_auth.this.token
}
