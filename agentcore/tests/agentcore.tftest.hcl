# Plan only: an apply would run the module's AWS CLI steps (terraform_data local-exec), which a mock cannot stop.
# Mock-only: mocked resources get random ARNs that fail provider ARN validation.
mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  mock_resource "aws_bedrockagentcore_agent_runtime" {
    defaults = {
      agent_runtime_arn = "arn:aws:bedrock-agentcore:us-east-1:123456789012:runtime/mock"
      agent_runtime_id  = "mock"
    }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-east-1" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_eks_cluster_auth" {
    defaults = { token = "mock-token" }
  }
  mock_data "aws_efs_access_point" {
    defaults = {
      arn             = "arn:aws:elasticfilesystem:us-east-1:123456789012:access-point/fsap-00000000000000000"
      file_system_arn = "arn:aws:elasticfilesystem:us-east-1:123456789012:file-system/fs-00000000000000000"
    }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
}
mock_provider "kubernetes" {}

override_data {
  target = data.terraform_remote_state.platform
  values = {
    outputs = {
      private_subnet_ids     = ["subnet-00000000000000000", "subnet-00000000000000001"]
      node_sg_id             = "sg-00000000000000000"
      cluster_name           = "acme-eks"
      cluster_endpoint       = "https://mock.eks.example"
      cluster_ca_certificate = "Y2E="
    }
  }
}

override_data {
  target = data.kubernetes_resource.backend_pvc
  values = {
    object = { spec = { volumeName = "pvc-backend" } }
  }
}

override_data {
  target = data.kubernetes_resource.backend_pv
  values = {
    object = { spec = { csi = { driver = "efs.csi.aws.com", volumeHandle = "fs-00000000000000000::fsap-00000000000000000" } } }
  }
}

override_data {
  target = data.kubernetes_secret_v1.helpdesk
  values = {
    data = { CCA_API_AUTH_TOKEN = "agent-token-value" }
  }
}

variables {
  deployment = {
    name       = "acme-prod"
    region     = "us-east-1"
    host       = "helpdesk.example.com"
    xterm_host = "xterm.example.com"
    account_id = "123456789012"
  }
  state = {
    bucket       = "duplo-helpdesk-tfstate"
    region       = "us-east-1"
    platform_key = "deployments/acme/platform.tfstate"
  }
  agent_image_tag = "1.2.3"
}

run "defaults" {
  command = plan

  assert {
    condition     = local.platform.private_subnet_ids == ["subnet-00000000000000000", "subnet-00000000000000001"] && local.platform.node_sg_id == "sg-00000000000000000"
    error_message = "the runtime must use the platform's private subnets and node security group"
  }
  assert {
    condition     = data.kubernetes_resource.backend_pvc.metadata[0].name == "duplo-ai-helpdesk-backend" && data.kubernetes_resource.backend_pvc.metadata[0].namespace == "helpdesk"
    error_message = "the backend PVC is <release>-backend in the helpdesk namespace when the release name contains the chart name"
  }
  assert {
    condition     = data.kubernetes_resource.backend_pv.metadata[0].name == "pvc-backend"
    error_message = "the PV must be the one the backend PVC is bound to"
  }
  assert {
    condition     = local.efs_access_point_id == "fsap-00000000000000000"
    error_message = "the access point must come from the backend PV's volumeHandle"
  }
  assert {
    condition     = data.kubernetes_secret_v1.helpdesk.metadata[0].name == "duplo-ai-helpdesk-secrets" && nonsensitive(data.kubernetes_secret_v1.helpdesk.data.CCA_API_AUTH_TOKEN) == "agent-token-value"
    error_message = "the agent token must come from <release>-secrets, key CCA_API_AUTH_TOKEN"
  }
  assert {
    condition     = local.backend_role_name == "acme-eks-helpdesk-backend-role"
    error_message = "the invoke policy goes on the backend's IRSA role from modules/helpdesk"
  }
  assert {
    condition     = local.agent_callback_base_url == "https://helpdesk.example.com"
    error_message = "the callback URL must be the helpdesk host"
  }
  assert {
    condition     = local.container_image_uri == "123456789012.dkr.ecr.us-east-1.amazonaws.com/quay/duplocloud/duplo-agent:1.2.3"
    error_message = "the image must be the agent tag in the account's quay.io mirror"
  }
  assert {
    condition     = local.runtime_name == "acme_prod_agent"
    error_message = "the runtime name must be <deployment.name>_agent with hyphens as underscores"
  }
  assert {
    condition     = output.runtime_arn == "arn:aws:bedrock-agentcore:us-east-1:123456789012:runtime/mock"
    error_message = "runtime_arn must be the module's runtime ARN"
  }
}

run "release_name_without_chart_name" {
  command = plan

  variables {
    helpdesk_release_name = "acme"
    helpdesk_namespace    = "support"
  }

  assert {
    condition     = data.kubernetes_resource.backend_pvc.metadata[0].name == "acme-helpdesk-backend" && data.kubernetes_resource.backend_pvc.metadata[0].namespace == "support"
    error_message = "the chart's fullname is <release>-helpdesk when the release name does not contain helpdesk"
  }
  assert {
    condition     = data.kubernetes_secret_v1.helpdesk.metadata[0].name == "acme-helpdesk-secrets" && data.kubernetes_secret_v1.helpdesk.metadata[0].namespace == "support"
    error_message = "the Secret name must follow the chart's fullname"
  }
}

run "overrides" {
  command = plan

  variables {
    agent_image_tag     = ""
    container_image_uri = "123456789012.dkr.ecr.us-east-1.amazonaws.com/duplo-agent:9.9.9"
    quay_mirror_prefix  = "unused"
    runtime_name        = "helpdesk_agent"
    subnet_ids          = ["subnet-00000000000000001"]
  }

  assert {
    condition     = local.container_image_uri == "123456789012.dkr.ecr.us-east-1.amazonaws.com/duplo-agent:9.9.9"
    error_message = "container_image_uri must override the mirror image"
  }
  assert {
    condition     = local.runtime_name == "helpdesk_agent"
    error_message = "runtime_name must override the derived name"
  }
  assert {
    condition     = local.subnet_ids == tolist(["subnet-00000000000000001"])
    error_message = "subnet_ids must override the platform's private subnets"
  }
}

run "pv_without_access_point" {
  command = plan

  override_data {
    target = data.kubernetes_resource.backend_pv
    values = {
      object = { spec = { csi = { driver = "efs.csi.aws.com", volumeHandle = "fs-00000000000000000" } } }
    }
  }

  expect_failures = [data.kubernetes_resource.backend_pv]
}

run "pvc_not_bound" {
  command = plan

  override_data {
    target = data.kubernetes_resource.backend_pvc
    values = {
      object = { spec = { volumeName = "" } }
    }
  }

  expect_failures = [data.kubernetes_resource.backend_pvc]
}

run "secret_without_token" {
  command = plan

  override_data {
    target = data.kubernetes_secret_v1.helpdesk
    values = {
      data = { Agent__ApiAuthToken = "agent-token-value" }
    }
  }

  expect_failures = [data.kubernetes_secret_v1.helpdesk]
}

run "platform_state_missing" {
  command = plan

  override_data {
    target = data.terraform_remote_state.platform
    values = {
      outputs = {}
    }
  }

  expect_failures = [data.terraform_remote_state.platform]
}

run "tag_or_uri_required" {
  command = plan

  variables {
    agent_image_tag = ""
  }

  expect_failures = [var.agent_image_tag]
}

run "tag_not_an_address" {
  command = plan

  variables {
    agent_image_tag = "quay.io/duplocloud/duplo-agent:1.2.3"
  }

  expect_failures = [var.agent_image_tag]
}

run "invalid_release_name" {
  command = plan

  variables {
    helpdesk_release_name = "Duplo_AI"
  }

  expect_failures = [var.helpdesk_release_name]
}

run "invalid_namespace" {
  command = plan

  variables {
    helpdesk_namespace = "-helpdesk"
  }

  expect_failures = [var.helpdesk_namespace]
}
