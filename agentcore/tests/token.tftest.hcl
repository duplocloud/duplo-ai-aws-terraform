# The provider reads the runtime's environment variables back. Without the secret mark on the token,
# a destroy and a plan that replaces the runtime print it.
# Mock-only: mocked resources get random ARNs that fail provider ARN validation.
mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-east-1" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
}

run "token_is_marked_secret" {
  command = plan

  module {
    source = "../modules/agentcore"
  }

  variables {
    name                    = "acme_prod_agent"
    container_image_uri     = "123456789012.dkr.ecr.us-east-1.amazonaws.com/quay/duplocloud/duplo-agent:1.2.3"
    subnet_ids              = ["subnet-00000000000000000", "subnet-00000000000000001"]
    security_group_ids      = ["sg-00000000000000000"]
    efs_access_point_id     = "fsap-00000000000000000"
    agent_callback_base_url = "https://helpdesk.example.com"
    agent_api_token         = "agent-token-value"
  }

  assert {
    condition     = issensitive(aws_bedrockagentcore_agent_runtime.this.environment_variables["CCA_API_AUTH_TOKEN"])
    error_message = "the runtime must carry the token as a secret value, or destroy prints it"
  }
}
