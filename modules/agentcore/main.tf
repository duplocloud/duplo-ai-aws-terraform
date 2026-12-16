data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_region" "current" {}

data "aws_efs_access_point" "this" {
  access_point_id = var.efs_access_point_id
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.region

  # <account>.dkr.ecr.<region>.amazonaws.com/<repository>(:tag | @digest)
  image = regex("^(?P<account>[0-9]{12})\\.dkr\\.ecr\\.(?P<region>[a-z0-9-]+)\\.amazonaws\\.com/(?P<repository>[^:@]+)(?P<separator>[:@])(?P<reference>.+)$", var.container_image_uri)

  # Start of both AWS CLI steps. The CLI does not get Terraform's credentials: it uses
  # aws_cli_profile, or else the shell's. So each step checks the CLI's account before it does anything.
  cli_prelude = <<-EOT
    set -euo pipefail
    command -v aws >/dev/null || { echo "This step needs the AWS CLI v2 (2.40.0 or later) on PATH." >&2; exit 1; }
    cli() { if [ -n "$CLI_PROFILE" ]; then aws --profile "$CLI_PROFILE" "$@"; else aws "$@"; fi; }
    if ! cli_account=$(cli sts get-caller-identity --region "$REGION" --query Account --output text); then
      echo "The AWS CLI could not sign in (error above). Give it credentials for account $ACCOUNT_ID: set aws_cli_profile, or export AWS_PROFILE or AWS keys." >&2
      exit 1
    fi
    if [ "$cli_account" != "$ACCOUNT_ID" ]; then
      echo "The AWS CLI is signed in to account $cli_account, but Terraform deploys to account $ACCOUNT_ID. Set aws_cli_profile to a profile for account $ACCOUNT_ID (or export AWS_PROFILE or AWS keys for it), then run terraform apply again." >&2
      exit 1
    fi
  EOT

  # Fixed by the agent image: uvicorn listens on 8000 (cca_server.py), and
  # CCA_ENABLE_AGENTCORE=true adds POST /invocations and POST /warmup to that server.
  agent_port = 8000

  environment_variables = merge(
    # Defaults that environment_variables can override: the network sandbox on (README, "Network
    # sandbox"), and Bedrock calls in the runtime's own Region (the agent otherwise uses us-east-1).
    { CCA_SANDBOX_NETWORK = "1", AWS_REGION = local.region },
    var.environment_variables,
    # Required by this setup. Set only from their own inputs.
    {
      CCA_ENABLE_AGENTCORE    = "true"
      EFS_DATA_DIR            = var.efs_mount_path
      AGENT_CALLBACK_BASE_URL = var.agent_callback_base_url
    },
  )

  # The complete UpdateAgentRuntime request, except the runtime ID and the agent token.
  runtime_configuration = {
    agentRuntimeArtifact = { containerConfiguration = { containerUri = var.container_image_uri } }
    roleArn              = aws_iam_role.runtime.arn
    networkConfiguration = {
      networkMode       = "VPC"
      networkModeConfig = { subnets = var.subnet_ids, securityGroups = var.security_group_ids }
    }
    protocolConfiguration = { serverProtocol = "HTTP", port = local.agent_port, path = "/invocations" }
    platformVersion       = "V2"
    hooksConfiguration = {
      build = { warmup = { action = { httpPost = { path = "/warmup", port = local.agent_port } } } }
    }
    lifecycleConfiguration = {
      idleRuntimeSessionTimeout = var.idle_session_timeout_seconds
      maxLifetime               = var.max_session_lifetime_seconds
    }
    filesystemConfigurations = [
      { efsAccessPoint = { accessPointArn = data.aws_efs_access_point.this.arn, mountPath = var.efs_mount_path } },
    ]
    environmentVariables = local.environment_variables
  }
}

# ---------------------------------------------------------------------------
# Execution role: what AgentCore, and code inside each microVM, runs as.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "runtime_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["bedrock-agentcore.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:${local.partition}:bedrock-agentcore:${local.region}:${local.account_id}:*"]
    }
  }
}

data "aws_iam_policy_document" "runtime" {
  statement {
    sid       = "PullAgentImage"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = ["arn:${local.partition}:ecr:${local.region}:${local.account_id}:repository/${local.image.repository}"]
  }

  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  # Only this runtime's log groups: AgentCore names them <runtime id>-<endpoint>, and a runtime ID
  # is the name, a hyphen and a suffix (names cannot contain hyphens, so no other runtime matches).
  statement {
    sid       = "RuntimeLogGroups"
    actions   = ["logs:DescribeLogStreams", "logs:CreateLogGroup"]
    resources = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws/bedrock-agentcore/runtimes/${var.name}-*"]
  }

  statement {
    sid       = "ListLogGroups"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:*"]
  }

  statement {
    sid       = "WriteRuntimeLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws/bedrock-agentcore/runtimes/${var.name}-*:log-stream:*"]
  }

  # No X-Ray or CloudWatch metrics (AWS's sample role has them for agents that send traces and
  # metrics; this agent sends neither).

  statement {
    sid     = "InvokeModels"
    actions = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream", "bedrock:ApplyGuardrail"]
    # Any Region: cross-Region inference profiles send requests to models in other Regions.
    resources = [
      "arn:${local.partition}:bedrock:*::foundation-model/*",
      "arn:${local.partition}:bedrock:*:${local.account_id}:*",
    ]
  }

  statement {
    # The Claude CLI lists inference profiles when it starts; without this it waits, then falls back.
    sid       = "ReadInferenceProfiles"
    actions   = ["bedrock:ListInferenceProfiles", "bedrock:GetInferenceProfile"]
    resources = ["*"]
  }

  statement {
    # The form AWS documents for EFS on AgentCore: only through this access point.
    sid       = "MountEfsAccessPoint"
    actions   = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"]
    resources = [data.aws_efs_access_point.this.file_system_arn]

    condition {
      test     = "ArnEquals"
      variable = "elasticfilesystem:AccessPointArn"
      values   = [data.aws_efs_access_point.this.arn]
    }
  }

  statement {
    sid       = "DescribeEfs"
    actions   = ["elasticfilesystem:DescribeMountTargets", "elasticfilesystem:DescribeAccessPoints", "elasticfilesystem:DescribeFileSystems"]
    resources = [data.aws_efs_access_point.this.file_system_arn, data.aws_efs_access_point.this.arn]
  }
}

resource "aws_iam_role" "runtime" {
  name                 = "${var.name}-runtime"
  description          = "Execution role of AgentCore runtime ${var.name} (helpdesk agent)"
  assume_role_policy   = data.aws_iam_policy_document.runtime_trust.json
  permissions_boundary = var.iam_permissions_boundary_arn
  tags                 = var.tags
}

resource "aws_iam_role_policy" "runtime" {
  name   = "agentcore-runtime"
  role   = aws_iam_role.runtime.id
  policy = data.aws_iam_policy_document.runtime.json
}

# ---------------------------------------------------------------------------
# The runtime.
#
# No Terraform provider can set protocolConfiguration.port: the agent listens on 8000 and
# AgentCore's HTTP default is 8080. The aws provider also cannot set hooksConfiguration (the
# warm-up hook). So Terraform creates the runtime only to own its ARN and its deletion, and
# terraform_data.runtime_configuration sets everything else with one AWS CLI call. README,
# "Why an AWS CLI step", has the details and how to remove the step later.
# ---------------------------------------------------------------------------

# Optional: the account's mirror of quay.io, where our agent releases are (README, "Agent image").
resource "aws_ecr_pull_through_cache_rule" "quay" {
  count = var.create_quay_mirror ? 1 : 0

  ecr_repository_prefix = var.quay_mirror_prefix
  upstream_registry_url = "quay.io"
}

# Makes sure the image is in ECR before AgentCore is given it: AgentCore refuses an image that ECR
# does not have yet, and never starts an ECR pull-through copy itself. If the image is missing, one
# registry request for it makes ECR copy it from the upstream registry of a pull-through cache rule
# (for example quay.io); the step then waits for the copy. Runs again when the image changes.
resource "terraform_data" "image" {
  triggers_replace = [var.container_image_uri]

  # The mirror must exist before the step asks it for the image.
  depends_on = [aws_ecr_pull_through_cache_rule.quay]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]

    environment = {
      AWS_PAGER   = ""
      REGION      = local.region
      ACCOUNT_ID  = local.account_id
      CLI_PROFILE = var.aws_cli_profile == null ? "" : var.aws_cli_profile
      IMAGE       = var.container_image_uri
      REGISTRY    = "${local.image.account}.dkr.ecr.${local.image.region}.amazonaws.com"
      REPOSITORY  = local.image.repository
      REFERENCE   = local.image.reference
      IMAGE_ID    = local.image.separator == "@" ? "imageDigest=${local.image.reference}" : "imageTag=${local.image.reference}"
    }

    command = <<-EOT
      ${local.cli_prelude}
      in_ecr() { cli ecr describe-images --region "$REGION" --repository-name "$REPOSITORY" --image-ids "$IMAGE_ID" >/dev/null 2>&1; }
      if in_ecr; then echo "$IMAGE is in ECR"; exit 0; fi
      command -v curl >/dev/null || { echo "$IMAGE is not in ECR yet, and this step needs curl to ask ECR for it." >&2; exit 1; }
      # The same request as docker pull's first one. The password goes to curl on stdin, not in its arguments.
      password=$(cli ecr get-login-password --region "$REGION")
      status=$(printf 'user = "AWS:%s"\n' "$password" | curl -s -K - -o /dev/null -w '%%{http_code}' \
        -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
        "https://$REGISTRY/v2/$REPOSITORY/manifests/$REFERENCE") || status=000
      if [ "$status" != "200" ]; then
        echo "$IMAGE is not in ECR, and ECR could not fetch it (HTTP $status). Push the image to ECR, or create an ECR pull-through cache rule for its registry (README, 'Agent image'). The identity running Terraform needs ecr:BatchGetImage and ecr:BatchImportUpstreamImage (and ecr:CreateRepository for the first image of a repository)." >&2
        exit 1
      fi
      echo "ECR is copying $IMAGE from its upstream registry"
      deadline=$((SECONDS + 900))
      until in_ecr; do
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "$IMAGE is still not in ECR after 15 minutes. Check the pull-through cache rule in the ECR console, then run terraform apply again." >&2
          exit 1
        fi
        sleep 10
      done
      echo "$IMAGE is in ECR"
    EOT
  }
}

resource "aws_bedrockagentcore_agent_runtime" "this" {
  agent_runtime_name = var.name
  role_arn           = aws_iam_role.runtime.arn

  # V1 on purpose. A V1 create does not build the container, so it cannot fail its health
  # check on the default port 8080. terraform_data.runtime_configuration moves it to V2.
  platform_version = "V1"

  # A placeholder: terraform_data.runtime_configuration sends the real token. It only marks the
  # value as secret in the state. The provider reads the variables back, so without the mark a
  # destroy, or a plan that replaces the runtime, prints the token.
  environment_variables = { CCA_API_AUTH_TOKEN = sensitive("set by runtime_configuration") }

  agent_runtime_artifact {
    container_configuration {
      container_uri = var.container_image_uri
    }
  }

  network_configuration {
    network_mode = "VPC"

    network_mode_config {
      subnets         = var.subnet_ids
      security_groups = var.security_group_ids
    }
  }

  tags = var.tags

  lifecycle {
    # terraform_data.runtime_configuration owns these. An update from the provider would send
    # UpdateAgentRuntime without the port and the hook, and the runtime would then fail.
    ignore_changes = [
      agent_runtime_artifact,
      description,
      environment_variables,
      filesystem_configuration,
      lifecycle_configuration,
      network_configuration,
      platform_version,
      protocol_configuration,
      role_arn,
    ]

    precondition {
      condition     = local.image.account == local.account_id && local.image.region == local.region
      error_message = "container_image_uri must be in ECR in account ${local.account_id}, Region ${local.region}; it is in account ${local.image.account}, Region ${local.image.region}. Push or replicate the image there first."
    }
  }

  # The role must be able to pull the image, and the image must be in ECR, before AgentCore checks it.
  depends_on = [aws_iam_role_policy.runtime, terraform_data.image]
}

# Sends the complete configuration with UpdateAgentRuntime, then waits for READY. It runs again
# when the runtime is created again, when any setting changes, and when the token changes.
# UpdateAgentRuntime replaces every setting, so the request always carries all of them.
resource "terraform_data" "runtime_configuration" {
  # On an image change the runtime itself stays; this keeps the new image's check first.
  depends_on = [terraform_data.image]

  triggers_replace = [
    aws_bedrockagentcore_agent_runtime.this.agent_runtime_id,
    local.runtime_configuration,
    sha256(var.agent_api_token), # shows as (sensitive value) in plans
  ]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]

    # REQUEST holds the token, so Terraform hides this step's progress lines. If the step
    # fails, the error shows its full output, which never contains the token.
    environment = {
      AWS_PAGER   = ""
      REGION      = local.region
      ACCOUNT_ID  = local.account_id
      CLI_PROFILE = var.aws_cli_profile == null ? "" : var.aws_cli_profile
      RUNTIME_ID  = aws_bedrockagentcore_agent_runtime.this.agent_runtime_id
      REQUEST = jsonencode(merge(local.runtime_configuration, {
        agentRuntimeId       = aws_bedrockagentcore_agent_runtime.this.agent_runtime_id
        environmentVariables = merge(local.environment_variables, { CCA_API_AUTH_TOKEN = var.agent_api_token })
      }))
    }

    command = <<-EOT
      ${local.cli_prelude}
      request=$(mktemp)  # readable by this user only; it holds the token
      trap 'rm -f "$request"' EXIT
      printf '%s' "$REQUEST" > "$request"
      echo "Applying the configuration to runtime $RUNTIME_ID"
      if ! version=$(cli bedrock-agentcore-control update-agent-runtime --region "$REGION" \
          --cli-input-json "file://$request" --query agentRuntimeVersion --output text); then
        echo "UpdateAgentRuntime failed (AWS error above). 'Unknown parameter' means the AWS CLI is older than 2.40.0: upgrade it. ConflictException means the runtime is still changing: wait until it is READY, then run terraform apply again." >&2
        exit 1
      fi
      echo "Version $version is building; on platform V2 this takes several minutes"
      deadline=$((SECONDS + 1800))
      while sleep 15; do
        state=$(cli bedrock-agentcore-control get-agent-runtime --region "$REGION" \
          --agent-runtime-id "$RUNTIME_ID" --query '[status, failureReason]' --output text)
        read -r status reason <<<"$state"
        case "$status" in
          READY) echo "Runtime $RUNTIME_ID version $version is READY"; exit 0 ;;
          *FAILED)
            echo "Runtime $RUNTIME_ID is $status: $reason" >&2
            echo "Build log: CloudWatch log group /aws/bedrock-agentcore/runtimes/$RUNTIME_ID-DEFAULT, streams build-logs-*. README 'Troubleshooting' lists the usual causes. Fix the cause, then run terraform apply again." >&2
            exit 1 ;;
        esac
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "Runtime $RUNTIME_ID is still $status after 30 minutes. Check it in the AgentCore console, then run terraform apply again." >&2
          exit 1
        fi
      done
    EOT
  }

  lifecycle {
    precondition {
      condition     = var.idle_session_timeout_seconds <= var.max_session_lifetime_seconds
      error_message = "idle_session_timeout_seconds (${var.idle_session_timeout_seconds}) must not be more than max_session_lifetime_seconds (${var.max_session_lifetime_seconds}). This is an AgentCore rule."
    }
  }
}

# ---------------------------------------------------------------------------
# Optional: let the helpdesk backend call the runtime. InvokeAgentRuntime only; the backend
# never stops sessions itself.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "backend_invoke" {
  statement {
    sid     = "InvokeHelpdeskAgentRuntime"
    actions = ["bedrock-agentcore:InvokeAgentRuntime"]
    resources = [
      aws_bedrockagentcore_agent_runtime.this.agent_runtime_arn,
      "${aws_bedrockagentcore_agent_runtime.this.agent_runtime_arn}/*",
    ]
  }
}

resource "aws_iam_role_policy" "backend_invoke" {
  count = var.backend_role_name == null ? 0 : 1

  name   = "${var.name}-invoke"
  role   = var.backend_role_name
  policy = data.aws_iam_policy_document.backend_invoke.json
}
