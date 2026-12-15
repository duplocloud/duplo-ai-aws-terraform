variable "cluster_name" {
  description = "EKS cluster name (used to name resources)"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs for EFS mount targets"
  type        = list(string)
}

variable "node_sg_id" {
  description = "Worker node security group ID (allowed NFS access)"
  type        = string
}

variable "eks_cluster_sg_id" {
  description = "EKS-managed cluster security group ID attached to all nodes"
  type        = string
}

variable "extra_node_sg_ids" {
  description = "More security groups of the worker nodes (an adopted cluster's self-managed or classic nodes), allowed NFS access too"
  type        = list(string)
  default     = []
  nullable    = false
}
