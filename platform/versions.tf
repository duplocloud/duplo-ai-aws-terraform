terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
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
      # The bare key still works. Switch to aws-apn-id-<Partner Central account ID> once known.
      "aws-apn-id" = "pc:5zoftfcthv6ktd7p523l4zrkl"
    })
  }
}
