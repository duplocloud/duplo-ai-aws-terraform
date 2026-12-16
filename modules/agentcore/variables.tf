variable "name" {
  description = "Runtime name, unique in the account and Region. Letters, digits and underscores only (AgentCore does not allow hyphens), starting with a letter, at most 48 characters. It also names the execution role. Changing it replaces the runtime, which then has a new ARN."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9_]{0,47}$", var.name))
    error_message = "name must start with a letter and contain only letters, digits and underscores (no hyphens), at most 48 characters. Example: helpdesk_agent."
  }
}

variable "container_image_uri" {
  description = "Agent image in Amazon ECR, in the account and Region Terraform deploys to, with a tag or digest. It must be an ARM64 build of an agent version with AgentCore support (CCA_ENABLE_AGENTCORE, POST /warmup) and EFS_DATA_DIR support."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/[^:@]+[:@].+$", var.container_image_uri))
    error_message = "container_image_uri must be an Amazon ECR image with a tag or digest, for example 123456789012.dkr.ecr.us-west-2.amazonaws.com/duplo-agent:1.2.3. AgentCore pulls images only from ECR: push or replicate the image there first."
  }
}

variable "subnet_ids" {
  description = "Private subnets for the runtime's network interfaces (VPC mode). They must be in Availability Zones that AgentCore supports, have outbound access (NAT or VPC endpoints), and at least one must share an Availability Zone with an EFS mount target."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 1 && length(var.subnet_ids) <= 16 && alltrue([for s in var.subnet_ids : can(regex("^subnet-[0-9a-zA-Z]{8,17}$", s))])
    error_message = "subnet_ids must hold 1 to 16 subnet IDs (subnet-...)."
  }
}

variable "security_group_ids" {
  description = "Security groups for the runtime's network interfaces. The EFS mount targets must accept TCP 2049 from them, and they must allow outbound HTTPS."
  type        = list(string)

  validation {
    condition     = length(var.security_group_ids) >= 1 && length(var.security_group_ids) <= 16 && alltrue([for s in var.security_group_ids : can(regex("^sg-[0-9a-zA-Z]{8,17}$", s))])
    error_message = "security_group_ids must hold 1 to 16 security group IDs (sg-...)."
  }
}

variable "efs_access_point_id" {
  description = "The install's EFS access point, the same one the helpdesk pods mount. It is the part after '::' in the backend PersistentVolume's spec.csi.volumeHandle (<fs-id>::<fsap-id>)."
  type        = string

  validation {
    condition     = can(regex("^fsap-[0-9a-f]{8,40}$", var.efs_access_point_id))
    error_message = "efs_access_point_id must look like fsap-00000000000000000. Find it in the backend PersistentVolume: kubectl get pv <name> -o jsonpath='{.spec.csi.volumeHandle}' prints <fs-id>::<fsap-id>."
  }
}

variable "efs_mount_path" {
  description = "Where the access point is mounted in each microVM. The agent's EFS_DATA_DIR is set to the same path. AgentCore allows exactly one level under /mnt."
  type        = string
  default     = "/mnt/efs"

  validation {
    condition     = can(regex("^/mnt/[A-Za-z0-9._-]+$", var.efs_mount_path))
    error_message = "efs_mount_path must be exactly one level under /mnt, for example /mnt/efs (an AgentCore rule)."
  }
}

variable "agent_callback_base_url" {
  description = "The helpdesk URL that the agent calls back for approvals and ask_human; the runtime's AGENT_CALLBACK_BASE_URL. Copy it from the install's agent Deployment (the portal URL on an integrated install). The runtime's subnets must be able to reach it."
  type        = string

  validation {
    condition     = can(regex("^https?://[^/]+", var.agent_callback_base_url))
    error_message = "agent_callback_base_url must be a URL such as https://helpdesk.example.com. Copy AGENT_CALLBACK_BASE_URL from the install's agent Deployment."
  }
}

variable "agent_api_token" {
  description = "The install's agent shared secret: the chart's Secret <fullname>-secrets, key CCA_API_AUTH_TOKEN (the backend has the same value as Agent__ApiAuthToken). The runtime gets it as CCA_API_AUTH_TOKEN, so the agent refuses calls without it, including calls from one ticket's sandbox to 127.0.0.1:8000. Do not write it in a .tfvars file; export TF_VAR_agent_api_token."
  type        = string
  sensitive   = true
  nullable    = false

  validation {
    condition     = length(trimspace(var.agent_api_token)) > 0
    error_message = "agent_api_token is empty. An empty token turns off the agent's API authentication. Set it to the install's agent shared secret: kubectl -n <namespace> get secret <fullname>-secrets -o jsonpath='{.data.CCA_API_AUTH_TOKEN}' | base64 -d"
  }
}

variable "environment_variables" {
  description = "More environment variables for the agent. They are merged over the module's default CCA_SANDBOX_NETWORK=1. The values show in plan output and in Terraform state: do not put secrets here. AgentCore limits the total size of the variables (the limit is smaller on platform V2)."
  type        = map(string)
  default     = {}

  validation {
    condition     = length(setintersection(keys(var.environment_variables), ["CCA_ENABLE_AGENTCORE", "EFS_DATA_DIR", "AGENT_CALLBACK_BASE_URL", "CCA_API_AUTH_TOKEN"])) == 0
    error_message = "Remove CCA_ENABLE_AGENTCORE, EFS_DATA_DIR, AGENT_CALLBACK_BASE_URL and CCA_API_AUTH_TOKEN from environment_variables. The module sets them itself, from efs_mount_path, agent_callback_base_url and agent_api_token."
  }
}

variable "idle_session_timeout_seconds" {
  description = "A ticket's microVM stops after this many seconds without a request (AgentCore idleRuntimeSessionTimeout). The next message then starts a new microVM (a cold start)."
  type        = number
  default     = 900

  validation {
    condition     = var.idle_session_timeout_seconds >= 60 && var.idle_session_timeout_seconds <= 28800
    error_message = "idle_session_timeout_seconds must be from 60 to 28800 (8 hours, the AgentCore maximum for microVMs)."
  }
}

variable "max_session_lifetime_seconds" {
  description = "A ticket's microVM stops after this many seconds, even when it is busy (AgentCore maxLifetime)."
  type        = number
  default     = 28800

  validation {
    condition     = var.max_session_lifetime_seconds >= 60 && var.max_session_lifetime_seconds <= 28800
    error_message = "max_session_lifetime_seconds must be from 60 to 28800 (8 hours, the AgentCore maximum for microVMs)."
  }
}

variable "backend_role_name" {
  description = "Name (not ARN) of the IAM role that the helpdesk backend runs as. When set, the module adds an inline policy to that role that allows only bedrock-agentcore:InvokeAgentRuntime on this runtime. Leave it null to grant that permission yourself."
  type        = string
  default     = null
}

variable "create_quay_mirror" {
  description = "Create the ECR pull-through cache rule that mirrors quay.io (our agent releases) under the ECR prefix quay_mirror_prefix. Then use container_image_uri = <account>.dkr.ecr.<region>.amazonaws.com/<prefix>/duplocloud/duplo-agent:<tag>. The rule covers the whole account and Region: create it from one install only, and leave this false where the rule already exists."
  type        = bool
  default     = false
}

variable "quay_mirror_prefix" {
  description = "ECR repository prefix of the quay.io mirror. Images appear under <prefix>/<quay path>."
  type        = string
  default     = "quay"

  validation {
    condition     = can(regex("^[a-z0-9]+(?:[._-][a-z0-9]+)*$", var.quay_mirror_prefix)) && length(var.quay_mirror_prefix) >= 2 && length(var.quay_mirror_prefix) <= 30
    error_message = "quay_mirror_prefix must be 2 to 30 lowercase letters, digits, dots, hyphens or underscores, for example quay."
  }
}

variable "aws_cli_profile" {
  description = "AWS CLI profile for the module's AWS CLI step. Leave null to use the shell's credentials (environment variables or AWS_PROFILE). The step stops if the CLI is signed in to another account than the one Terraform deploys to, for example when the provider assumes a role in a customer account: then set this to a profile for that account."
  type        = string
  default     = null
}

variable "iam_permissions_boundary_arn" {
  description = "Permissions boundary for the execution role, for accounts that require one on every IAM role. Leave null for none."
  type        = string
  default     = null

  validation {
    condition     = var.iam_permissions_boundary_arn == null || can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:policy/.+$", var.iam_permissions_boundary_arn))
    error_message = "iam_permissions_boundary_arn must be an IAM policy ARN, for example arn:aws:iam::123456789012:policy/boundary."
  }
}

variable "tags" {
  description = "Tags for the runtime and its execution role."
  type        = map(string)
  default     = {}
}
