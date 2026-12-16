variable "deployment" {
  description = "Deployment identity: { name, region, host, xterm_host, account_id }. Use the same values as the platform and app roots."
  type = object({
    name       = string
    region     = string
    host       = string
    xterm_host = string
    account_id = string
  })
}

variable "state" {
  description = "Where the platform root's state lives: { bucket, region, platform_key }"
  type = object({
    bucket       = string
    region       = string
    platform_key = string
  })
}

variable "agent_image_tag" {
  description = "Tag of the agent release to run, from quay.io/duplocloud/duplo-agent. It must be an agent version with AgentCore support. The runtime pulls it through the account's ECR mirror of quay.io (quay_mirror_prefix). Not needed when container_image_uri is set."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.agent_image_tag != "" || var.container_image_uri != null
    error_message = "Set agent_image_tag to the tag of an agent release with AgentCore support, for example 1.2.3, or set container_image_uri to a full ECR image."
  }

  validation {
    condition     = var.agent_image_tag == "" || can(regex("^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$", var.agent_image_tag))
    error_message = "agent_image_tag must be an image tag only, for example 1.2.3: letters, digits, '.', '_' and '-', at most 128 characters. For a full image address, use container_image_uri."
  }
}

variable "container_image_uri" {
  description = "Full agent image in ECR (<account>.dkr.ecr.<region>.amazonaws.com/<repository>:<tag>), in the deployment's account and Region. Overrides agent_image_tag and quay_mirror_prefix. Leave null to use the quay.io mirror."
  type        = string
  default     = null
}

variable "create_quay_mirror" {
  description = "Create the ECR pull-through cache rule that mirrors quay.io under quay_mirror_prefix. There is one rule per account and Region: set this to false when the rule already exists (for example, created by another install)."
  type        = bool
  default     = true
  nullable    = false
}

variable "quay_mirror_prefix" {
  description = "ECR repository prefix of the quay.io mirror. The agent image is <account>.dkr.ecr.<region>.amazonaws.com/<prefix>/duplocloud/duplo-agent:<agent_image_tag>."
  type        = string
  default     = "quay"
  nullable    = false
}

variable "helpdesk_release_name" {
  description = "Helm release name of the helpdesk. Use the app root's helpdesk.values.release_name. This root reads the release's backend volume and agent token from the cluster."
  type        = string
  default     = "duplo-ai-helpdesk"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9]{0,51}[a-z0-9])?$", var.helpdesk_release_name))
    error_message = "helpdesk_release_name must be a Helm release name: lowercase letters, digits and '-', at most 53 characters. Use the app root's helpdesk.values.release_name (default duplo-ai-helpdesk)."
  }
}

variable "helpdesk_namespace" {
  description = "Kubernetes namespace of the helpdesk release. Use the app root's helpdesk.values.namespace."
  type        = string
  default     = "helpdesk"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$", var.helpdesk_namespace))
    error_message = "helpdesk_namespace must be a Kubernetes namespace name: lowercase letters, digits and '-', at most 63 characters. Use the app root's helpdesk.values.namespace (default helpdesk)."
  }
}

variable "subnet_ids" {
  description = "Private subnets for the microVMs. Leave null for all private subnets of the platform state. Set it when one of those is in an Availability Zone that AgentCore does not support."
  type        = list(string)
  default     = null
}

variable "runtime_name" {
  description = "AgentCore runtime name: letters, digits and underscores, starting with a letter, at most 48 characters. It also names the execution role. Leave null for <deployment.name>_agent (hyphens become underscores). Changing it replaces the runtime, which then has a new ARN."
  type        = string
  default     = null
}

variable "idle_session_timeout_seconds" {
  description = "A ticket's microVM stops after this many seconds without a request (60 to 28800). The next message then starts a new microVM."
  type        = number
  default     = 900
  nullable    = false
}

variable "max_session_lifetime_seconds" {
  description = "A ticket's microVM stops after this many seconds, even when it is busy (60 to 28800)."
  type        = number
  default     = 28800
  nullable    = false
}

variable "environment_variables" {
  description = "More environment variables for the agent. Values show in plans and in state: no secrets."
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "aws_cli_profile" {
  description = "AWS CLI profile for the AWS CLI steps (bash and AWS CLI 2.40 or later). Leave null to use the shell's credentials. The steps stop if the CLI is signed in to another account than deployment.account_id."
  type        = string
  default     = null
}

variable "iam_permissions_boundary_arn" {
  description = "Permissions boundary for the runtime's execution role, for accounts that require one on every IAM role. Leave null for none."
  type        = string
  default     = null
}

variable "common_tags" {
  description = "Tags applied to all resources"
  type        = map(string)
  default     = {}
}
