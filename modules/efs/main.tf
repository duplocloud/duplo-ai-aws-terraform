locals {
  # Every security group the worker nodes may use; a duplicate (an adopted cluster whose node SG is the cluster SG)
  # is dropped, so a deployment created before extra_node_sg_ids existed plans no change.
  nfs_source_sg_ids = distinct(compact(concat([var.node_sg_id, var.eks_cluster_sg_id], var.extra_node_sg_ids)))
}

resource "aws_security_group" "efs" {
  name        = "${var.cluster_name}-efs-sg"
  description = "Allow NFS access from EKS worker nodes"
  vpc_id      = var.vpc_id

  ingress {
    from_port       = 2049
    to_port         = 2049
    protocol        = "tcp"
    security_groups = local.nfs_source_sg_ids
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.cluster_name}-efs-sg" }
}

resource "aws_efs_file_system" "this" {
  creation_token = "${var.cluster_name}-efs"
  encrypted      = true

  tags = { Name = "${var.cluster_name}-efs" }
}

resource "aws_efs_mount_target" "this" {
  count           = length(var.private_subnet_ids)
  file_system_id  = aws_efs_file_system.this.id
  subnet_id       = var.private_subnet_ids[count.index]
  security_groups = [aws_security_group.efs.id]
}
