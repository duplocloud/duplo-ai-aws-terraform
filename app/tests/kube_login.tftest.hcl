# Mock-only: mocked resources get random ARNs that fail provider ARN validation.
mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  mock_resource "aws_iam_policy" {
    defaults = { arn = "arn:aws:iam::123456789012:policy/mock" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-east-1" }
  }
  mock_data "aws_eks_cluster_auth" {
    defaults = { token = "mock-token" }
  }
}
mock_provider "helm" {}
# Mock-only: the mock cannot honour `length`, so assertions check the configured length.
mock_provider "random" {}
# Mock-only: the ingress status is only known after the ALB controller reconciles.
# The upgrader CronJob is only known after the bootstrap hook installs it.
mock_provider "kubernetes" {
  mock_data "kubernetes_ingress_v1" {
    defaults = {
      status = [{
        load_balancer = [{
          ingress = [{ hostname = "k8s-helpdesk-abc.us-east-1.elb.amazonaws.com", ip = "" }]
        }]
      }]
    }
  }
  mock_data "kubernetes_resource" {
    defaults = {
      object = {
        metadata = {
          labels = {
            "helm.sh/chart"             = "helpdesk-upgrader-0.6.28"
            "app.kubernetes.io/version" = "0.6.28"
          }
        }
        spec = {
          jobTemplate = {
            spec = {
              template = {
                spec = {
                  containers = [{
                    image = "quay.io/duplocloud/duplo-helpdesk-upgrader:0.6.28"
                  }]
                }
              }
            }
          }
        }
      }
    }
  }
}

override_data {
  target = data.terraform_remote_state.platform
  values = {
    outputs = {
      vpc_id                         = "vpc-1"
      private_subnet_ids             = ["s1", "s2"]
      public_subnet_ids              = ["p1", "p2"]
      cluster_name                   = "acme-eks"
      cluster_endpoint               = "https://mock.eks.example"
      cluster_ca_certificate         = "Y2E="
      oidc_provider_arn              = "arn:aws:iam::123456789012:oidc-provider/oidc.mock/id/ABC"
      oidc_provider_url              = "oidc.mock/id/ABC"
      node_sg_id                     = "sg-node"
      cluster_sg_id                  = "sg-cluster"
      alb_sg_id                      = "sg-alb"
      node_role_name                 = "acme-eks-node-role"
      efs_id                         = "fs-123"
      bucket_arn                     = "arn:aws:s3:::acme-bucket"
      userdata_bucket_arn            = "arn:aws:s3:::acme-userdata"
      bucket_name                    = "acme-bucket"
      userdata_bucket_name           = "acme-userdata"
      certificate_arn                = "arn:aws:acm:us-east-1:123456789012:certificate/abc"
      certificate_validation_records = []
      route53_zone_id                = "Z123"
      dns_mode                       = "route53"
    }
  }
}

variables {
  deployment = {
    name       = "acme"
    region     = "us-east-1"
    host       = "helpdesk.example.com"
    xterm_host = "xterm.example.com"
    account_id = "123456789012"
  }
  state = {
    bucket       = "duplo-helpdesk-tfstate-123456789012"
    region       = "us-east-1"
    platform_key = "deployments/acme/platform.tfstate"
  }
  addons = { mode = "create", values = {} }
  helpdesk = {
    mode = "create"
    values = {
      login_method      = "local"
      local_admin_email = "admin@example.com"
    }
  }
  secrets = {
    licensing_token      = "lic-token-value"
    local_admin_password = "pa,ss\\word"
  }
  common_tags = { owner = "test" }
}

run "default_eks_auth" {
  command = plan

  assert {
    condition     = length(data.aws_eks_cluster_auth.this) == 1
    error_message = "the default kube_login reads the EKS auth token data source"
  }
}

run "kubeconfig_mode" {
  command = plan

  variables {
    kube_login = "kubeconfig"
  }

  assert {
    condition     = length(data.aws_eks_cluster_auth.this) == 0
    error_message = "kube_login = kubeconfig must not read the EKS auth token data source"
  }
}

run "rejects_unknown_kube_login" {
  command = plan

  variables {
    kube_login = "exec"
  }

  expect_failures = [var.kube_login]
}
