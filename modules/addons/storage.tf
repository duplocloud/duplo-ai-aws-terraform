resource "kubernetes_storage_class_v1" "efs" {
  count = var.create_efs_storage_class ? 1 : 0

  metadata {
    name = "ai-studio-efs"
  }

  storage_provisioner = "efs.csi.aws.com"
  reclaim_policy      = "Retain"
  volume_binding_mode = "Immediate"

  parameters = {
    provisioningMode = "efs-ap"
    fileSystemId     = var.efs_id
    directoryPerms   = "700"
  }

  depends_on = [helm_release.efs_csi]
}

# The cluster's default StorageClass: EKS 1.30 and later mark none, so a volume claim that names no class
# would stay Pending. Switch it off on a cluster that already has a `gp3` class (or another default): a second
# default makes the class of an unnamed claim ambiguous.
resource "kubernetes_storage_class_v1" "ebs_gp3" {
  count = var.create_gp3_storage_class ? 1 : 0

  metadata {
    name = "gp3"
    annotations = {
      "storageclass.kubernetes.io/is-default-class" = "true"
    }
  }

  storage_provisioner    = "ebs.csi.aws.com"
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true

  parameters = {
    type      = "gp3"
    encrypted = "true"
  }

  depends_on = [aws_eks_addon.ebs_csi]
}

# Releases up to v0.3.0 created both classes without count.
moved {
  from = kubernetes_storage_class_v1.efs
  to   = kubernetes_storage_class_v1.efs[0]
}

moved {
  from = kubernetes_storage_class_v1.ebs_gp3
  to   = kubernetes_storage_class_v1.ebs_gp3[0]
}
