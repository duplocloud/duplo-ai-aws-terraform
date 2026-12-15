locals {
  external_dns = var.external_dns_enabled && var.install_external_dns

  # IRSA trust policies for each add-on service account
  irsa_alb_trust = templatefile("${path.module}/templates/irsa-trust.json.tpl", {
    oidc_provider_arn = var.oidc_provider_arn
    oidc_provider_url = var.oidc_provider_url
    namespace         = "kube-system"
    service_account   = "aws-load-balancer-controller"
  })

  irsa_efs_trust = templatefile("${path.module}/templates/irsa-trust.json.tpl", {
    oidc_provider_arn = var.oidc_provider_arn
    oidc_provider_url = var.oidc_provider_url
    namespace         = "kube-system"
    service_account   = "efs-csi-controller-sa"
  })

  irsa_extdns_trust = templatefile("${path.module}/templates/irsa-trust.json.tpl", {
    oidc_provider_arn = var.oidc_provider_arn
    oidc_provider_url = var.oidc_provider_url
    namespace         = "kube-system"
    service_account   = "external-dns"
  })

  irsa_ebs_trust = templatefile("${path.module}/templates/irsa-trust.json.tpl", {
    oidc_provider_arn = var.oidc_provider_arn
    oidc_provider_url = var.oidc_provider_url
    namespace         = "kube-system"
    service_account   = "ebs-csi-controller-sa"
  })
}

# Each add-on can be switched off (install_* variables) for a cluster that already runs it: installing it again
# fails (Helm release name in use, EKS add-on already present). All default to on. Turning one off after an apply
# uninstalls what this state installed.

# ── AWS Load Balancer Controller ───────────────────────────────────────────────
resource "aws_iam_policy" "alb" {
  count = var.install_alb_controller ? 1 : 0

  name   = "${var.cluster_name}-alb-controller-policy"
  policy = file("${path.module}/templates/alb-iam-policy.json")
}

resource "aws_iam_role" "alb" {
  count = var.install_alb_controller ? 1 : 0

  name               = "${var.cluster_name}-alb-controller-role"
  assume_role_policy = local.irsa_alb_trust
}

resource "aws_iam_role_policy_attachment" "alb" {
  count = var.install_alb_controller ? 1 : 0

  role       = aws_iam_role.alb[0].name
  policy_arn = aws_iam_policy.alb[0].arn
}

resource "helm_release" "alb_controller" {
  count = var.install_alb_controller ? 1 : 0

  name       = "aws-load-balancer-controller"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  version    = var.alb_controller_chart_version
  namespace  = "kube-system"
  timeout    = 600

  set {
    name  = "clusterName"
    value = var.cluster_name
  }

  set {
    name  = "serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn"
    value = aws_iam_role.alb[0].arn
  }

  set {
    name  = "vpcId"
    value = var.vpc_id
  }

  depends_on = [aws_iam_role_policy_attachment.alb]
}

# ── EFS CSI Driver ────────────────────────────────────────────────────────────
resource "aws_iam_role" "efs" {
  count = var.install_efs_csi ? 1 : 0

  name               = "${var.cluster_name}-efs-csi-role"
  assume_role_policy = local.irsa_efs_trust
}

resource "aws_iam_role_policy_attachment" "efs" {
  count = var.install_efs_csi ? 1 : 0

  role       = aws_iam_role.efs[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEFSCSIDriverPolicy"
}

resource "helm_release" "efs_csi" {
  count = var.install_efs_csi ? 1 : 0

  name       = "aws-efs-csi-driver"
  repository = "https://kubernetes-sigs.github.io/aws-efs-csi-driver/"
  chart      = "aws-efs-csi-driver"
  version    = var.efs_csi_chart_version
  namespace  = "kube-system"

  set {
    name  = "controller.serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn"
    value = aws_iam_role.efs[0].arn
  }

  depends_on = [aws_iam_role_policy_attachment.efs]
}

# ── External DNS ──────────────────────────────────────────────────────────────
resource "aws_iam_policy" "external_dns" {
  count = local.external_dns ? 1 : 0

  name = "${var.cluster_name}-external-dns-policy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["route53:ChangeResourceRecordSets"]
        Resource = "arn:aws:route53:::hostedzone/*"
      },
      {
        Effect = "Allow"
        Action = [
          "route53:ListHostedZones",
          "route53:ListResourceRecordSets"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_role" "external_dns" {
  count = local.external_dns ? 1 : 0

  name               = "${var.cluster_name}-external-dns-role"
  assume_role_policy = local.irsa_extdns_trust
}

resource "aws_iam_role_policy_attachment" "external_dns" {
  count = local.external_dns ? 1 : 0

  role       = aws_iam_role.external_dns[0].name
  policy_arn = aws_iam_policy.external_dns[0].arn
}

resource "helm_release" "external_dns" {
  count = local.external_dns ? 1 : 0

  name       = "external-dns"
  repository = "https://kubernetes-sigs.github.io/external-dns/"
  chart      = "external-dns"
  version    = var.external_dns_chart_version
  namespace  = "kube-system"

  set {
    name  = "serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn"
    value = aws_iam_role.external_dns[0].arn
  }

  dynamic "set" {
    for_each = var.external_dns_domain_filter != "" ? [var.external_dns_domain_filter] : []
    content {
      name  = "domainFilters[0]"
      value = set.value
    }
  }

  depends_on = [aws_iam_role_policy_attachment.external_dns]
}

# ── EBS CSI Driver (managed addon) ────────────────────────────────────────────
resource "aws_iam_role" "ebs_csi" {
  count = var.install_ebs_csi ? 1 : 0

  name               = "${var.cluster_name}-ebs-csi-role"
  assume_role_policy = local.irsa_ebs_trust
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  count = var.install_ebs_csi ? 1 : 0

  role       = aws_iam_role.ebs_csi[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}

resource "aws_eks_addon" "ebs_csi" {
  count = var.install_ebs_csi ? 1 : 0

  cluster_name                = var.cluster_name
  addon_name                  = "aws-ebs-csi-driver"
  service_account_role_arn    = aws_iam_role.ebs_csi[0].arn
  resolve_conflicts_on_create = "OVERWRITE"

  depends_on = [aws_iam_role_policy_attachment.ebs_csi]
}

# ── Node Role Permissions (S3 + Bedrock + AssumeRole for all pods) ────────────
# Only on a node role this repo created (cluster mode `create`). An adopted cluster's node role belongs to its
# owner and is never modified: the Helpdesk pods that need AWS access get it from their own IRSA roles (see
# modules/helpdesk), which carry the same bucket, Bedrock and sts:AssumeRole rights.
resource "aws_iam_policy" "node_permissions" {
  count = var.attach_node_permissions ? 1 : 0

  name = "${var.cluster_name}-node-permissions-policy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      var.s3_bucket_arn != "" && var.s3_userdata_bucket_arn != "" ? [
        {
          Effect = "Allow"
          Action = [
            "s3:GetObject",
            "s3:PutObject",
            "s3:DeleteObject",
            "s3:ListBucket",
            "s3:GetBucketLocation"
          ]
          Resource = [
            var.s3_bucket_arn,
            "${var.s3_bucket_arn}/*",
            var.s3_userdata_bucket_arn,
            "${var.s3_userdata_bucket_arn}/*"
          ]
        }
      ] : [],
      [
        {
          Effect = "Allow"
          Action = [
            "bedrock:InvokeModel",
            "bedrock:InvokeModelWithResponseStream",
            "bedrock:ListFoundationModelAgreementOffers",
            "bedrock:CreateFoundationModelAgreement",
            "bedrock:ListFoundationModels",
            "bedrock:GetFoundationModel",
            "bedrock:ListCustomModels",
            "bedrock:GetCustomModel",
            "bedrock:CreateModelInvocationJob",
            "bedrock:GetModelInvocationJob",
            "bedrock:ListModelInvocationJobs",
            "bedrock:StopModelInvocationJob"
          ]
          Resource = "*"
        },
        {
          Effect   = "Allow"
          Action   = "sts:AssumeRole"
          Resource = "*"
        },
        {
          Effect = "Allow"
          Action = [
            "elasticfilesystem:DescribeMountTargets",
            "elasticfilesystem:DescribeFileSystems",
            "elasticfilesystem:DescribeAccessPoints"
          ]
          Resource = "*"
        }
      ]
    )
  })
}

resource "aws_iam_role_policy_attachment" "node_permissions" {
  count = var.attach_node_permissions ? 1 : 0

  role       = var.node_role_name
  policy_arn = aws_iam_policy.node_permissions[0].arn
}

# Releases up to v0.1.1 created these without count.
moved {
  from = aws_iam_policy.node_permissions
  to   = aws_iam_policy.node_permissions[0]
}

moved {
  from = aws_iam_role_policy_attachment.node_permissions
  to   = aws_iam_role_policy_attachment.node_permissions[0]
}

# Releases up to v0.3.0 installed every add-on without count.
moved {
  from = aws_iam_policy.alb
  to   = aws_iam_policy.alb[0]
}

moved {
  from = aws_iam_role.alb
  to   = aws_iam_role.alb[0]
}

moved {
  from = aws_iam_role_policy_attachment.alb
  to   = aws_iam_role_policy_attachment.alb[0]
}

moved {
  from = helm_release.alb_controller
  to   = helm_release.alb_controller[0]
}

moved {
  from = aws_iam_role.efs
  to   = aws_iam_role.efs[0]
}

moved {
  from = aws_iam_role_policy_attachment.efs
  to   = aws_iam_role_policy_attachment.efs[0]
}

moved {
  from = helm_release.efs_csi
  to   = helm_release.efs_csi[0]
}

moved {
  from = aws_iam_role.ebs_csi
  to   = aws_iam_role.ebs_csi[0]
}

moved {
  from = aws_iam_role_policy_attachment.ebs_csi
  to   = aws_iam_role_policy_attachment.ebs_csi[0]
}

moved {
  from = aws_eks_addon.ebs_csi
  to   = aws_eks_addon.ebs_csi[0]
}
