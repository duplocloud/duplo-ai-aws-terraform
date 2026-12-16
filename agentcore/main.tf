data "terraform_remote_state" "platform" {
  backend = "s3"

  config = {
    bucket = var.state.bucket
    key    = var.state.platform_key
    region = var.state.region
  }

  lifecycle {
    postcondition {
      condition     = alltrue([for k in ["cluster_name", "cluster_endpoint", "cluster_ca_certificate", "private_subnet_ids", "node_sg_id"] : try(length(self.outputs[k]) > 0, false)])
      error_message = "The platform state s3://${var.state.bucket}/${var.state.platform_key} is missing cluster_name, cluster_endpoint, cluster_ca_certificate, private_subnet_ids or node_sg_id. Apply the platform and app roots first, and set state to the platform root's state bucket, region and key."
    }
  }
}

locals {
  platform = {
    private_subnet_ids     = data.terraform_remote_state.platform.outputs.private_subnet_ids
    node_sg_id             = data.terraform_remote_state.platform.outputs.node_sg_id
    cluster_name           = data.terraform_remote_state.platform.outputs.cluster_name
    cluster_endpoint       = data.terraform_remote_state.platform.outputs.cluster_endpoint
    cluster_ca_certificate = data.terraform_remote_state.platform.outputs.cluster_ca_certificate
  }

  # The chart's fullname: the release name when it contains the chart name (helpdesk), else <release>-helpdesk.
  helpdesk_fullname = strcontains(var.helpdesk_release_name, "helpdesk") ? var.helpdesk_release_name : "${var.helpdesk_release_name}-helpdesk"
  backend_pvc_name  = "${local.helpdesk_fullname}-backend"
  secret_name       = "${local.helpdesk_fullname}-secrets"

  # The backend PV's volumeHandle is <fs-id>::<fsap-id> (storage class ai-studio-efs, provisioningMode efs-ap).
  efs_access_point_id = regex("::(fsap-[0-9a-f]+)$", data.kubernetes_resource.backend_pv.object.spec.csi.volumeHandle)[0]

  runtime_name            = coalesce(var.runtime_name, "${replace(var.deployment.name, "/[^A-Za-z0-9_]/", "_")}_agent")
  container_image_uri     = var.container_image_uri != null ? var.container_image_uri : "${var.deployment.account_id}.dkr.ecr.${var.deployment.region}.amazonaws.com/${var.quay_mirror_prefix}/duplocloud/duplo-agent:${var.agent_image_tag}"
  agent_callback_base_url = "https://${var.deployment.host}"
  subnet_ids              = coalesce(var.subnet_ids, local.platform.private_subnet_ids)
  # The IRSA role that modules/helpdesk gives the backend.
  backend_role_name = "${local.platform.cluster_name}-helpdesk-backend-role"
}

data "aws_eks_cluster_auth" "this" {
  name = local.platform.cluster_name
}

# Generic reads: the typed PV and PVC data sources return spec as blocks, which tofu test cannot override.
data "kubernetes_resource" "backend_pvc" {
  api_version = "v1"
  kind        = "PersistentVolumeClaim"

  metadata {
    name      = local.backend_pvc_name
    namespace = var.helpdesk_namespace
  }

  lifecycle {
    postcondition {
      condition     = try(self.object.spec.volumeName, "") != ""
      error_message = "PersistentVolumeClaim ${var.helpdesk_namespace}/${local.backend_pvc_name} is missing or not bound to a volume. Apply the app root first, and set helpdesk_release_name and helpdesk_namespace to the app root's helpdesk.values.release_name and namespace."
    }
  }
}

data "kubernetes_resource" "backend_pv" {
  api_version = "v1"
  kind        = "PersistentVolume"

  metadata {
    name = data.kubernetes_resource.backend_pvc.object.spec.volumeName
  }

  lifecycle {
    postcondition {
      condition     = can(regex("::fsap-[0-9a-f]+$", try(self.object.spec.csi.volumeHandle, "")))
      error_message = "PersistentVolume ${self.metadata[0].name} (claim ${var.helpdesk_namespace}/${local.backend_pvc_name}) has volumeHandle \"${try(self.object.spec.csi.volumeHandle, "")}\", which names no EFS access point (want <fs-id>::<fsap-id>). AgentCore mounts EFS only through an access point: the backend volume must come from the ai-studio-efs storage class (provisioningMode efs-ap)."
    }
  }
}

data "kubernetes_secret_v1" "helpdesk" {
  metadata {
    name      = local.secret_name
    namespace = var.helpdesk_namespace
  }

  lifecycle {
    postcondition {
      condition     = try(trimspace(self.data.CCA_API_AUTH_TOKEN) != "", false)
      error_message = "Secret ${var.helpdesk_namespace}/${local.secret_name} is missing or has no CCA_API_AUTH_TOKEN key (the agent shared secret). Apply the app root first, with a helpdesk chart version that sets this key."
    }
  }
}

module "agentcore" {
  source = "../modules/agentcore"

  name                    = local.runtime_name
  container_image_uri     = local.container_image_uri
  subnet_ids              = local.subnet_ids
  security_group_ids      = [local.platform.node_sg_id]
  efs_access_point_id     = local.efs_access_point_id
  agent_callback_base_url = local.agent_callback_base_url
  agent_api_token         = data.kubernetes_secret_v1.helpdesk.data.CCA_API_AUTH_TOKEN
  backend_role_name       = local.backend_role_name

  create_quay_mirror           = var.create_quay_mirror
  quay_mirror_prefix           = var.quay_mirror_prefix
  idle_session_timeout_seconds = var.idle_session_timeout_seconds
  max_session_lifetime_seconds = var.max_session_lifetime_seconds
  environment_variables        = var.environment_variables
  aws_cli_profile              = var.aws_cli_profile
  iam_permissions_boundary_arn = var.iam_permissions_boundary_arn
}
