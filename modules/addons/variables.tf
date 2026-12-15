variable "cluster_name" {
  description = "EKS cluster name"
  type        = string
}

variable "oidc_provider_arn" {
  description = "ARN of the OIDC provider for IRSA"
  type        = string
}

variable "oidc_provider_url" {
  description = "URL of the OIDC provider (without https://)"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "efs_id" {
  description = "EFS filesystem ID used by the EFS storage class"
  type        = string
}

variable "node_role_name" {
  description = "IAM role name for EKS worker nodes (to attach the node permissions policy)"
  type        = string
}

variable "attach_node_permissions" {
  description = "Attach the node permissions policy to node_role_name. Only for a node role this repo created: an adopted cluster's node role is never modified."
  type        = bool
  default     = true
  nullable    = false
}

variable "install_alb_controller" {
  description = "Install the AWS Load Balancer Controller (Helm release aws-load-balancer-controller) and its IRSA role. Off for a cluster that already runs it."
  type        = bool
  default     = true
  nullable    = false
}

variable "install_efs_csi" {
  description = "Install the EFS CSI driver (Helm release aws-efs-csi-driver) and its IRSA role. Off for a cluster that already runs it."
  type        = bool
  default     = true
  nullable    = false
}

variable "install_ebs_csi" {
  description = "Install the EKS add-on aws-ebs-csi-driver and its IRSA role. Off for a cluster that already runs an EBS CSI driver."
  type        = bool
  default     = true
  nullable    = false
}

variable "install_external_dns" {
  description = "Install external-dns when external_dns_enabled (Route 53 DNS mode). Off for a cluster that already runs it."
  type        = bool
  default     = true
  nullable    = false
}

variable "create_efs_storage_class" {
  description = "Create the ai-studio-efs StorageClass on efs_id. Off for a cluster that already has it."
  type        = bool
  default     = true
  nullable    = false
}

variable "create_gp3_storage_class" {
  description = "Create the gp3 StorageClass (Helpdesk's volumes ask for it by name). Off for a cluster that already has one; gp3_storage_class_default decides whether it is the default class."
  type        = bool
  default     = true
  nullable    = false
}

variable "gp3_storage_class_default" {
  description = "Mark the gp3 StorageClass as the cluster's default class. Off for a cluster that already has another default class."
  type        = bool
  default     = true
  nullable    = false
}

variable "external_dns_enabled" {
  description = "Install external-dns (only useful when a Route53 zone is managed)"
  type        = bool
  default     = false
  nullable    = false
}

variable "external_dns_domain_filter" {
  description = "Domain filter for External DNS. Leave empty to manage all zones."
  type        = string
  default     = ""
  nullable    = false
}

variable "alb_controller_chart_version" {
  description = "Helm chart version for aws-load-balancer-controller"
  type        = string
  default     = "1.7.1"
  nullable    = false
}

variable "efs_csi_chart_version" {
  description = "Helm chart version for aws-efs-csi-driver"
  type        = string
  default     = "2.5.6"
  nullable    = false
}

variable "external_dns_chart_version" {
  description = "Helm chart version for external-dns"
  type        = string
  default     = "1.14.3"
  nullable    = false
}

variable "s3_bucket_arn" {
  description = "ARN of the main S3 bucket. Empty string disables the node role's S3 access statement."
  type        = string
  default     = ""
  nullable    = false
}

variable "s3_userdata_bucket_arn" {
  description = "ARN of the userdata S3 bucket. Empty string disables the node role's S3 access statement."
  type        = string
  default     = ""
  nullable    = false
}
