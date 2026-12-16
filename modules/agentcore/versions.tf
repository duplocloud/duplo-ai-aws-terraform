terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # 6.68.0 added platform_version, the newest aws_bedrockagentcore_agent_runtime
      # argument that main.tf names (in ignore_changes).
      version = "~> 6.68"
    }
  }
}

# No provider block: the caller's aws provider decides the account, the Region and the
# credentials (for example assume_role into a customer account). See README, "Use".
