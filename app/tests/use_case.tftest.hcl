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

# Anthropic's use case form (Amazon Bedrock first-time use). Cloud Setup sets bedrock_use_case_on_file after reading
# the account's form, because AWS refuses a second, different form and the form can never be changed or deleted.

run "submits_when_named_and_not_on_file" {
  command = plan

  variables {
    helpdesk = {
      mode = "create"
      values = {
        login_method             = "local"
        local_admin_email        = "admin@example.com"
        use_case_company_name    = "Acme"
        use_case_company_website = "https://acme.example.com"
        use_case_industry        = "Technology"
      }
    }
  }

  assert {
    condition     = module.helpdesk.bedrock_use_case_submitted
    error_message = "the use case form should be submitted when a company is named and none is on file"
  }
  assert {
    condition = jsondecode(module.helpdesk.bedrock_use_case_form_data) == {
      companyName         = "Acme"
      companyWebsite      = "https://acme.example.com"
      intendedUsers       = "0"
      industryOption      = "Technology"
      otherIndustryOption = ""
      useCases            = "DuploCloud AI: an AI DevOps assistant for our own engineers. It works tickets about our cloud infrastructure: troubleshooting, summarizing issues, and generating infrastructure code and documentation."
    }
    error_message = "the form must carry exactly the six keys AWS expects"
  }
}

run "skips_when_on_file" {
  command = plan

  variables {
    helpdesk = {
      mode = "create"
      values = {
        login_method             = "local"
        local_admin_email        = "admin@example.com"
        use_case_company_name    = "Acme"
        use_case_company_website = "https://acme.example.com"
        use_case_industry        = "Technology"
        bedrock_use_case_on_file = true
      }
    }
  }

  assert {
    condition     = !module.helpdesk.bedrock_use_case_submitted
    error_message = "the use case form must not be submitted when the account already has one"
  }
}

run "skips_when_no_company" {
  command = plan

  assert {
    condition     = !module.helpdesk.bedrock_use_case_submitted
    error_message = "the use case form must not be submitted without a company name"
  }
}

run "rejects_http_website" {
  command = plan

  variables {
    helpdesk = {
      mode   = "create"
      values = { login_method = "local", local_admin_email = "admin@example.com", use_case_company_website = "http://acme.com" }
    }
  }

  expect_failures = [var.helpdesk]
}

run "rejects_bare_domain" {
  command = plan

  variables {
    helpdesk = {
      mode   = "create"
      values = { login_method = "local", local_admin_email = "admin@example.com", use_case_company_website = "acme.com" }
    }
  }

  expect_failures = [var.helpdesk]
}

run "rejects_website_with_path" {
  command = plan

  variables {
    helpdesk = {
      mode   = "create"
      values = { login_method = "local", local_admin_email = "admin@example.com", use_case_company_website = "https://acme.com/about" }
    }
  }

  expect_failures = [var.helpdesk]
}

run "accepts_https_website" {
  command = plan

  variables {
    helpdesk = {
      mode   = "create"
      values = { login_method = "local", local_admin_email = "admin@example.com", use_case_company_website = "https://acme.com/" }
    }
  }
}

run "skips_when_company_is_blank" {
  command = plan

  variables {
    helpdesk = {
      mode = "create"
      values = {
        login_method             = "local"
        local_admin_email        = "admin@example.com"
        use_case_company_name    = "  "
        use_case_company_website = "https://acme.example.com"
        use_case_industry        = "Technology"
      }
    }
  }

  assert {
    condition     = !module.helpdesk.bedrock_use_case_submitted
    error_message = "a blank company name must not submit a form AWS would keep for good"
  }
}

run "rejects_company_without_website" {
  command = plan

  variables {
    helpdesk = {
      mode   = "create"
      values = { login_method = "local", local_admin_email = "admin@example.com", use_case_company_name = "Acme", use_case_industry = "Technology" }
    }
  }

  expect_failures = [var.helpdesk]
}

run "rejects_company_without_industry" {
  command = plan

  variables {
    helpdesk = {
      mode   = "create"
      values = { login_method = "local", local_admin_email = "admin@example.com", use_case_company_name = "Acme", use_case_company_website = "https://acme.example.com", use_case_industry = " " }
    }
  }

  expect_failures = [var.helpdesk]
}

# A submitted form can't be changed, so later edits must plan no change to it.
run "submitted_form" {
  command = apply

  variables {
    helpdesk = {
      mode = "create"
      values = {
        login_method             = "local"
        local_admin_email        = "admin@example.com"
        use_case_company_name    = "Acme"
        use_case_company_website = "https://acme.example.com"
        use_case_industry        = "Technology"
      }
    }
  }
}

run "edits_after_submission_are_ignored" {
  command = plan

  variables {
    helpdesk = {
      mode = "create"
      values = {
        login_method             = "local"
        local_admin_email        = "admin@example.com"
        use_case_company_name    = "Acme Renamed"
        use_case_company_website = "https://renamed.example.com"
        use_case_industry        = "Retail"
      }
    }
  }

  assert {
    condition     = jsondecode(module.helpdesk.bedrock_use_case_form_data).companyName == "Acme"
    error_message = "an edited company name must not plan a change to the submitted form (AWS refuses it)"
  }
}
