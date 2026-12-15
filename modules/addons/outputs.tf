output "alb_controller_role_arn" {
  description = "IAM role ARN for the AWS Load Balancer Controller; empty when not installed"
  value       = try(aws_iam_role.alb[0].arn, "")
}

output "efs_csi_role_arn" {
  description = "IAM role ARN for the EFS CSI Driver; empty when not installed"
  value       = try(aws_iam_role.efs[0].arn, "")
}

output "external_dns_enabled" {
  description = "Whether external-dns is installed"
  value       = local.external_dns
}

output "external_dns_role_arn" {
  description = "IAM role ARN for External DNS; empty when disabled"
  value       = try(aws_iam_role.external_dns[0].arn, "")
}

output "ebs_csi_role_arn" {
  description = "IAM role ARN for the EBS CSI Driver; empty when not installed"
  value       = try(aws_iam_role.ebs_csi[0].arn, "")
}

output "storage_class_name" {
  description = "Kubernetes StorageClass name for EFS (ai-studio-efs, created here or already on the cluster)"
  value       = try(kubernetes_storage_class_v1.efs[0].metadata[0].name, "ai-studio-efs")
}

output "node_permissions_attached" {
  description = "Whether the node permissions policy is attached to the node role (never on an adopted cluster's node role)"
  value       = length(aws_iam_role_policy_attachment.node_permissions) == 1
}

output "installed" {
  description = "Which add-ons this module manages (true) or leaves to the cluster (false)"
  value = {
    alb_controller    = var.install_alb_controller
    efs_csi           = var.install_efs_csi
    ebs_csi           = var.install_ebs_csi
    external_dns      = local.external_dns
    efs_storage_class = var.create_efs_storage_class
    gp3_storage_class = var.create_gp3_storage_class
    gp3_default       = var.create_gp3_storage_class && var.gp3_storage_class_default
  }
}
