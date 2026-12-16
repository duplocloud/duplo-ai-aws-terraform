# Helpdesk agent on Amazon Bedrock AgentCore Runtime (Terraform)

This folder creates what one helpdesk install needs to run its AI agent on **AgentCore Runtime**:
AWS runs the agent image (the same image as the Kubernetes pod) in one microVM (a small virtual
machine) per ticket. The helpdesk backend calls it with the AWS API `InvokeAgentRuntime`.
It is a module: it works in any account and Region that the caller's AWS provider points at.

## What it creates

| Resource | Why |
|---|---|
| IAM role `<name>-runtime` with inline policy `agentcore-runtime` | The execution role. AgentCore uses it to pull the image and write logs. Code in each microVM uses it to call Bedrock and mount EFS. |
| AgentCore runtime `<name>` | The agent: VPC mode in your private subnets; the install's EFS access point at `/mnt/efs`; HTTP on port 8000, path `/invocations`; platform V2; the build warm-up hook `POST /warmup`; idle timeout and maximum lifetime; environment variables. |
| `terraform_data.image` | An AWS CLI step that makes sure the image is in ECR before AgentCore gets it, and fills an ECR mirror (pull-through cache) when it is not. See [Agent image](#agent-image). |
| `terraform_data.runtime_configuration` | An AWS CLI step that applies the runtime's settings. Needed because no Terraform provider can set the port yet. See [Why an AWS CLI step](#why-an-aws-cli-step). |
| Inline policy `<name>-invoke` on the backend's role (optional) | Lets the backend call `bedrock-agentcore:InvokeAgentRuntime` on this runtime (`<ARN>` and `<ARN>/*`), and nothing else. Created only when `backend_role_name` is set. The backend never calls `StopRuntimeSession`, so it is not granted. |

AWS also creates two things outside Terraform. `terraform destroy` does not delete them:
- the service-linked role `AWSServiceRoleForBedrockAgentCoreNetwork`, on the first VPC-mode runtime in the account;
- the log group `/aws/bedrock-agentcore/runtimes/<runtime id>-DEFAULT`, on first start.

### Execution role permissions

Only what the agent needs:

| Permission | Resource | Why |
|---|---|---|
| `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer` | the image's repository | AgentCore pulls the image |
| `ecr:GetAuthorizationToken` | `*` (ECR offers no narrower resource) | ECR sign-in |
| `logs:CreateLogGroup`, `logs:DescribeLogStreams` | this runtime's log groups, `/aws/bedrock-agentcore/runtimes/<name>-*` | AgentCore writes the agent's output to CloudWatch |
| `logs:CreateLogStream`, `logs:PutLogEvents` | the log streams in those groups | same |
| `logs:DescribeLogGroups` | log groups in this account and Region (read-only) | part of AWS's documented execution role |
| `bedrock:InvokeModel`, `bedrock:InvokeModelWithResponseStream` | foundation models in any Region; this account's Bedrock resources (inference profiles) | model calls when the backend sends no LLM provider credentials. Any model, because the agent can use other models than Claude; any Region, for cross-Region inference profiles |
| `bedrock:ApplyGuardrail` | this account's guardrails, in any Region | a ticket with a Bedrock guardrail, when the backend sends no LLM provider credentials. Without it, Bedrock refuses every model call of that ticket (HTTP 403) |
| `bedrock:ListInferenceProfiles`, `bedrock:GetInferenceProfile` | `*` (read-only) | the Claude CLI calls them when it starts |
| `elasticfilesystem:ClientMount`, `elasticfilesystem:ClientWrite` | the file system, **only through the access point** (`elasticfilesystem:AccessPointArn` condition) | the EFS mount |
| `elasticfilesystem:DescribeMountTargets`, `DescribeAccessPoints`, `DescribeFileSystems` | the file system and the access point (read-only) | AgentCore checks the EFS setup |

Not granted: X-Ray and CloudWatch metrics. AWS's sample role has them for agents that send traces
and metrics; this agent sends neither. Add them yourself if you turn on AgentCore observability.

The trust policy lets only `bedrock-agentcore.amazonaws.com` assume the role, for sources in this
account and Region. `iam_permissions_boundary_arn` adds a permissions boundary.

## Why an AWS CLI step

The runtime needs settings that the Terraform providers cannot set yet. Checked on 2026-11-19
against the newest releases:

| Setting (API field) | Value we need | `hashicorp/aws` 6.73.0, `aws_bedrockagentcore_agent_runtime` | `hashicorp/awscc` 1.110.0, `awscc_bedrockagentcore_runtime` | CloudFormation `AWS::BedrockAgentCore::Runtime` |
|---|---|---|---|---|
| image, role, VPC, environment variables, tags | | yes (resource added in 6.17.0) | yes (resource added in 1.57.0) | yes |
| idle timeout and maximum lifetime (`lifecycleConfiguration`) | 900 s, 28800 s | yes (since 6.17.0) | yes | yes |
| EFS access point (`filesystemConfigurations`) | `/mnt/efs` | yes (6.46.0) | yes | yes |
| platform version (`platformVersion`) | V2 | yes (6.68.0) | yes | yes |
| protocol (`protocolConfiguration.serverProtocol`) | HTTP | yes | yes | yes |
| **serving port** (`protocolConfiguration.port`) | **8000** | **no** | **no** (the field is a plain string) | **no** (the field is a plain string) |
| invocation path (`protocolConfiguration.path`) | `/invocations` | no | no | no |
| **warm-up hook** (`hooksConfiguration`) | `POST /warmup` | **no** | **no** | yes (in the live registry schema, not yet in the published docs) |

The port decides it. The agent's server listens on port 8000 (fixed in `cca_server.py`). For
HTTP, AgentCore's default port is 8080. On platform V2, AgentCore starts the container during
create and update, and the create fails if `/ping` is not healthy within 120 seconds. So a
runtime that any of these providers creates fails for our image. (The path is not a problem:
`/invocations` is the default.) `terraform validate` itself rejects `port` in
`protocol_configuration` and rejects `hooks_configuration` with provider 6.73.0.

What this module does instead (the narrowest working setup we found):
1. Terraform creates the runtime with the native resource, with the basic settings only and on
   **platform V1**. AWS documents that a V1 create reaches READY in seconds; the 120-second
   container health check belongs to the V2 build. Terraform now owns the runtime's ARN, tags
   and deletion.
2. `terraform_data.runtime_configuration` runs one
   `aws bedrock-agentcore-control update-agent-runtime` with the complete configuration
   (port 8000, the hook, V2, EFS, environment, lifecycle) and waits until the runtime is READY.
   `UpdateAgentRuntime` replaces every setting (a field that is left out is removed), so the
   request always carries all of them. The step runs again when the runtime is created again,
   when any setting changes, and when the token changes.
3. `ignore_changes` on the runtime stops the provider from sending its own update, which would
   remove the port and the hook.

What this means for you:
- `terraform plan` shows a change as a new value of `terraform_data.runtime_configuration`
  (the request, without the token), which "must be replaced". The token shows as
  `(sensitive value)`.
- Terraform notices when the runtime is deleted or its tags change, but not other changes made
  outside Terraform. To send the configuration again:
  `terraform apply -replace=terraform_data.runtime_configuration` (with the module's address
  in front when you call it as a module).
- Terraform hides the step's progress lines, because its input contains the token. If the step
  fails, Terraform prints its full output (checked with Terraform 1.5.5). The output never
  contains the token.
- Every change is one runtime update: several minutes on V2.

**Removing the step later.** When `aws_bedrockagentcore_agent_runtime` supports the port, the
path and `hooks_configuration`: put all settings on the resource (with
`platform_version = "V2"`), delete `ignore_changes` and `terraform_data.runtime_configuration`,
and check that `terraform plan` shows no unexpected change. The runtime keeps its ARN. Watch the
[provider changelog](https://github.com/hashicorp/terraform-provider-aws/blob/main/CHANGELOG.md).

## Prerequisites

Where you run Terraform:
- OpenTofu or Terraform 1.10 or later. Provider `hashicorp/aws` `~> 6.68` (validated with 6.73.0).
- **bash and the AWS CLI v2, version 2.40.0 or later** (the first version with
  `hooksConfiguration`), on `PATH`. The CLI does not get Terraform's credentials: it uses
  `aws_cli_profile`, or else the shell's (environment variables or `AWS_PROFILE`). Before it
  changes anything, the step checks that the CLI is signed in to the account Terraform deploys
  to, and stops if not. If your provider assumes a role (for example into a customer's account),
  set `aws_cli_profile` to a profile for that account.

In AWS:
- **The agent image in ECR, in the same account and Region** (a precondition checks this).
  AgentCore pulls images only from ECR. See [Agent image](#agent-image) for using our quay.io
  releases without copying them yourself. It must be an ARM64 build (AgentCore microVMs are ARM64)
  of an agent version with AgentCore support (`CCA_ENABLE_AGENTCORE`: `GET /ping`,
  `POST /invocations`, `POST /warmup`) and `EFS_DATA_DIR` support. An image without
  `POST /warmup` fails the build hook.
- **Private subnets** in Availability Zones that AgentCore supports (us-west-2: `usw2-az1`,
  `usw2-az2`, `usw2-az3`; [list](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/agentcore-vpc.html#agentcore-supported-azs)),
  with outbound access through NAT or VPC endpoints to ECR (`ecr.api`, `ecr.dkr`, and S3 for the
  image layers), CloudWatch Logs, Bedrock, and the callback URL. A public subnet gives no
  internet access.
- **EFS network path.** A mount target in at least one of the subnets' Availability Zones. The
  mount targets' security group must accept TCP 2049 from the runtime's security group, and the
  runtime's group must allow it out. If one group is used for both, it needs a rule that allows
  TCP 2049 from itself.
- **The access point's POSIX user** should be 1001:1001, the agent container's `appuser`, as the
  pods' access point already is. Every file operation runs as that user.
- **Service-linked role.** On the first VPC-mode runtime in the account, AWS creates
  `AWSServiceRoleForBedrockAgentCoreNetwork`. For that, the identity that runs Terraform needs
  `iam:CreateServiceLinkedRole` for `network.bedrock-agentcore.amazonaws.com` (the AWS managed
  policy `BedrockAgentCoreFullAccess` has it).
- The identity that runs Terraform also needs: AgentCore runtime create, get, update, delete and
  tagging; `iam:PassRole` on the execution role; IAM role and inline-policy management (also on
  the backend's role when `backend_role_name` is set, and the right to set a role's permissions
  boundary when `iam_permissions_boundary_arn` is set); `elasticfilesystem:DescribeAccessPoints`;
  `sts:GetCallerIdentity`; `ecr:DescribeImages` and `ecr:GetAuthorizationToken` on the image's
  repository. With a pull-through cache, also `ecr:BatchGetImage`, `ecr:BatchImportUpstreamImage`
  and, for the first image of a repository, `ecr:CreateRepository`.

In the helpdesk:
- A backend and UI with AgentCore support (DUPLOAI-5601): the Agent SDK form's connection type
  Amazon Bedrock AgentCore, with its Runtime ARN field.

## Agent image

AgentCore runs only images from Amazon ECR, and it refuses an image that ECR does not have yet.
Our releases are on quay.io (public). Two ways to get them into ECR:

- **ECR mirror (pull-through cache), recommended.** Once per account and Region, either set
  `create_quay_mirror = true` (the module creates the rule; do it from one install only), or:
  ```bash
  aws ecr create-pull-through-cache-rule --ecr-repository-prefix quay --upstream-registry-url quay.io
  ```
  Then set `container_image_uri` to
  `<account>.dkr.ecr.<region>.amazonaws.com/quay/duplocloud/duplo-agent:<tag>`. Before it creates or
  updates the runtime, the module checks that the tag is in ECR. If it is not, the module asks ECR for
  it once, and ECR copies it from quay.io; the module waits for the copy (20 s to 2 min in tests).
  So a new release is only a new `<tag>`. ECR checks quay.io for a newer copy of a tag at most once a
  day, and keeps every tag it copied (about 1.3 GB per architecture): add an ECR lifecycle policy to
  expire old ones.
- **Copy it yourself:** pull from quay.io, push to your own ECR repository, and use that address.

The image must have an ARM64 build; our multi-architecture releases do.

## Inputs

The account and Region are not inputs: they come from the caller's AWS provider. Use the Region
of the install's VPC and EFS file system; it must support AgentCore Runtime platform V2.

| Name | Type | Default | Description |
|---|---|---|---|
| `name` | string | required | Runtime name: letters, digits, underscores; no hyphens; at most 48 characters. Also names the role. Changing it replaces the runtime (new ARN). |
| `container_image_uri` | string | required | ECR image with tag or digest, same account and Region. |
| `subnet_ids` | list(string) | required | Private subnets for the runtime (1 to 16). |
| `security_group_ids` | list(string) | required | Security groups for the runtime (1 to 16). |
| `efs_access_point_id` | string | required | The install's access point (`fsap-...`): the part after `::` in the backend PersistentVolume's `spec.csi.volumeHandle`. The module looks up its ARN and file system. |
| `efs_mount_path` | string | `/mnt/efs` | Mount path in the microVM; also the agent's `EFS_DATA_DIR`. One level under `/mnt` (an AgentCore rule). |
| `agent_callback_base_url` | string | required | The agent's `AGENT_CALLBACK_BASE_URL`: copy it from the install's agent Deployment. Must be reachable from the subnets. |
| `agent_api_token` | string, **sensitive** | **required** | The agent shared secret, passed as `CCA_API_AUTH_TOKEN`. See [The agent token](#the-agent-token-required). Never in a `.tfvars` file. |
| `environment_variables` | map(string) | `{}` | More environment variables, merged over the defaults. No secrets: values show in plans and state. |
| `idle_session_timeout_seconds` | number | `900` | A microVM stops after this many idle seconds (60 to 28800; at most the lifetime). |
| `max_session_lifetime_seconds` | number | `28800` | A microVM stops after this many seconds even when busy (60 to 28800). |
| `backend_role_name` | string | `null` | The backend's IAM role name. When set, the module adds the invoke-only policy to it. |
| `create_quay_mirror` | bool | `false` | Create the ECR pull-through cache rule for quay.io (one per account and Region). |
| `quay_mirror_prefix` | string | `quay` | ECR prefix of that mirror. |
| `aws_cli_profile` | string | `null` | AWS CLI profile for the CLI step. Set it when the provider's account is not the shell's (for example `assume_role`); the step stops on a mismatch. |
| `iam_permissions_boundary_arn` | string | `null` | Permissions boundary for the execution role, for accounts that require one. |
| `tags` | map(string) | `{}` | Tags for the runtime and the role. |

## Environment variables

| Variable | Value | Set by |
|---|---|---|
| `CCA_ENABLE_AGENTCORE` | `true` | the module, always. It adds `GET /ping`, `POST /invocations` and `POST /warmup` to the agent. |
| `EFS_DATA_DIR` | `efs_mount_path` | the module, always. The agent keeps tickets, agents, projects, skills and workspaces there. |
| `AGENT_CALLBACK_BASE_URL` | `agent_callback_base_url` | the module, always |
| `CCA_API_AUTH_TOKEN` | `agent_api_token` | the module, always (secret) |
| `CCA_SANDBOX_NETWORK` | `1` | the module, as a default; `environment_variables` can override it. See [Network sandbox](#network-sandbox-admins-read-this). |
| `AWS_REGION` | the deploy Region | the module, as a default; `environment_variables` can override it. The agent sends Bedrock calls there (without it, to `us-east-1`). |
| anything else | | `environment_variables` |

The runtime does not read the Helm values. Settings the chart gives the agent pod that you may
need to copy into `environment_variables`:
- `CCA_SANDBOX_ALLOWED_DOMAINS`, `CCA_SANDBOX_DENIED_DOMAINS`, `CCA_SANDBOX_ALLOW_DEFAULTS`,
  `CCA_SANDBOX_DERIVE_HOSTS` (from `duploAgent.networkEgress.*`). The chart's defaults are the
  agent's own defaults, so copy them only if your install changed them.
- `RELEASE_TAG`, optional: the agent reports it on `/version`.

Do not copy: `AGENT_CALLBACK_INTERNAL_BASE_URL` (an in-cluster name that the microVM cannot
reach; without it, callbacks use the ticket's own token), `DOCKER_HOST` and
`CCA_ENABLE_DOCKER` (no Docker daemon in the microVM), `CCA_GRACEFUL_SHUTDOWN_TIMEOUT` (pod drain
only). For Langfuse and Azure keys, see [Known gaps](#known-gaps).

Never set `CCA_AUTO_APPROVE_COMMANDS=true` outside local tests: commands would run without the
user's approval.

## The agent token (required)

`agent_api_token` is the install's agent shared secret. The runtime gets it as
`CCA_API_AUTH_TOKEN`, and the agent then refuses calls that do not carry it. **Without it, a script
in one ticket's sandbox can call the agent's own API on `127.0.0.1:8000` and act on other
tickets.**

- Where to get it: the chart puts one value under two keys, `Agent__ApiAuthToken` (backend) and
  `CCA_API_AUTH_TOKEN` (agent), in the Secret `<fullname>-secrets`:
  ```bash
  export TF_VAR_agent_api_token="$(kubectl -n <namespace> get secret <fullname>-secrets \
    -o jsonpath='{.data.CCA_API_AUTH_TOKEN}' | base64 -d)"
  ```
  If the key is missing, the install's chart is older than the shared token: upgrade the chart
  (it then creates the token; `secrets.agentApiAuthToken` in the Helm values sets it to a value
  you choose), and use the same value here.
- The backend must send it too. With the backend's AgentCore change (DUPLOAI-5601) it does so by
  itself: it sends the token to every agent saved with a Runtime ARN.
  No `Agent__PlatformHosts` entry is needed. A backend without that change sends no token, and every
  call to the runtime gets HTTP 401.
- Terraform state holds the token: the provider reads the runtime's environment variables back.
  Keep state in an encrypted backend with restricted access.

## Network sandbox (admins read this)

The module sets `CCA_SANDBOX_NETWORK=1`: the agent's network sandbox is on by default.

Why: on AgentCore, the EFS volume reaches the microVM through an NFS proxy on the microVM's own
loopback address (`127.0.0.1:20xxx`). That proxy serves the whole shared volume, the
files of every ticket. A ticket's Bash commands can reach loopback unless the network sandbox is
on. With the sandbox on, Bash runs in an empty network namespace. In a test runtime, Bash could
reach allow-listed domains only: not `127.0.0.1:8000`, and not the metadata addresses
`169.254.169.254` and `169.254.170.2` (where code in a microVM can get the execution role's keys).

**The admin's Global toggle on Agent Policies → Network Egress overrides `CCA_SANDBOX_NETWORK` on
every message.** For AgentCore installs, keep that toggle **on**. If an admin turns it off, a
ticket's Bash can reach the NFS proxy again.

## Use

**As a module** from your own Terraform. Your provider picks the account and Region:

```hcl
provider "aws" {
  region = "us-west-2"
  # assume_role { role_arn = "arn:aws:iam::<customer account>:role/<deploy role>" }
}

module "helpdesk_agent" {
  source = "git::https://github.com/duplocloud/duplo-ai-aws-terraform.git//modules/agentcore?ref=<tag>"

  name                    = "helpdesk_agent"
  container_image_uri     = "<account>.dkr.ecr.<region>.amazonaws.com/<repository>:<tag>"
  subnet_ids              = ["subnet-..."]
  security_group_ids      = ["sg-..."]
  efs_access_point_id     = "fsap-..."
  agent_callback_base_url = "https://<helpdesk host>"
  agent_api_token         = var.agent_api_token  # sensitive; see "The agent token"
  # aws_cli_profile       = "<profile for the customer account>"  # needed with assume_role
}
```

**From this repository's [`agentcore/`](../../agentcore/) root**, for an install made with this
repository. The root reads the subnets, the security group, the access point and the token itself.
See the root README, "Optional: Amazon Bedrock AgentCore".

A first apply takes several minutes: a V2 build took 4–6 minutes per update in tests, and the
warm-up hook can add up to 2 minutes.

## Outputs

| Name | Use |
|---|---|
| `runtime_arn` | Enter it as the agent's Runtime ARN in the helpdesk UI. |
| `runtime_id` | For the AWS CLI and console. Logs: `/aws/bedrock-agentcore/runtimes/<id>-DEFAULT`. |
| `execution_role_arn` | The identity that code in each microVM runs as. |

## Connect the helpdesk to the runtime

1. Backend IAM: the backend's role needs `bedrock-agentcore:InvokeAgentRuntime` on the runtime.
   Set `backend_role_name` and the module adds it, or grant it yourself.
   Use a role that only the backend has (IRSA or EKS Pod Identity); the `agentcore` root does. If the
   backend uses its node's role, every pod on those nodes gets this permission. Such a pod can start
   microVMs, which cost money, but the agent answers its chats with HTTP 401 without the
   [agent token](#the-agent-token-required).
2. Token: the backend's `Agent__ApiAuthToken` and `agent_api_token` must be the same value.
3. In the helpdesk UI, Admin → Agent SDKs, add the agent (or edit it): connection type
   **Amazon Bedrock AgentCore**, Runtime ARN `terraform output -raw runtime_arn`. The backend
   gives the agent an internal address and sends its requests to that runtime.
4. In the admin UI, keep the Global toggle on Agent Policies → Network Egress **on**.

Non-ticket calls (titles, embeddings, the network-policy page, dashboards) go to the backend's
`AgentBaseUrl`, which stays on an agent pod.

## Known gaps

1. **Token rotation.** AWS keeps running sessions on the runtime version they started on until
   they end. After a token change, a ticket whose microVM started earlier can get HTTP 401 until
   that microVM stops (idle timeout or maximum lifetime). The agent's
   `CCA_API_AUTH_TOKEN_PREVIOUS` is not wired in.
2. **No input for other secrets.** The chart gives the pod `LANGFUSE_*` and `AZURE_*` keys. The
   chart's Langfuse host is an in-cluster Service, which the microVM cannot reach anyway. An
   install that needs one of them needs a sensitive input like `agent_api_token`.
3. Permissions are the agent's minimum. If the install's agent pod role has more, add them. Two
   guardrail cases also need more: a guardrail in another account (`bedrock:ApplyGuardrail` on its
   ARN), and one encrypted with your own KMS key (`kms:Decrypt` on the key).
4. Subnets in `use1-az6` (an Availability Zone that only V2 supports) fail step 1, the V1 create.
5. Changing `name` replaces the runtime, so its ARN changes. Update the agent's Runtime ARN.
6. Not set: `allowedPorts` (session endpoints), `requestHeaderConfiguration`,
   `authorizerConfiguration` (inbound calls stay on IAM, SigV4), `resourceConfigurations`, and
   `metadataConfiguration`. AWS reports `requireMMDSV2: true` without it being set.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Step stops: "The AWS CLI is signed in to account X, but Terraform deploys to account Y" | The provider uses other credentials than the shell (for example `assume_role`) | Set `aws_cli_profile` to a profile for account Y, or export credentials for it. |
| Image step stops: "is not in ECR, and ECR could not fetch it (HTTP 404)" | The tag is not in ECR, and no pull-through cache rule matches its repository, or the tag does not exist on quay.io | Check the tag; create the rule (see [Agent image](#agent-image)) or push the image. |
| Step stops: "The AWS CLI could not sign in" | The CLI has no credentials, or `aws_cli_profile` names a missing profile | Export credentials or fix the profile name. |
| Step fails with `UPDATE_FAILED` and a health check message | The image does not answer `/ping` on port 8000: not ARM64, or an agent version without AgentCore support | Use an ARM64 image of an agent version with AgentCore support. Read the `build-logs-*` streams in the runtime's log group. |
| `UPDATE_FAILED` that names the warm-up hook | The image has no `POST /warmup`, or the warm-up took over 120 s | Use an agent version with AgentCore support. |
| `Unknown parameter in input` | AWS CLI older than 2.40.0 | Upgrade the AWS CLI. |
| `ConflictException` | The runtime is still changing | Wait until it is READY, then apply again. |
| `CREATE_FAILED`: "unsupported availability zones" | A subnet is in an Availability Zone that AgentCore does not support | Set `subnet_ids` to subnets in supported zones, then apply again. |
| A ticket fails; the log shows "Access denied" when mounting EFS | The role lacks `ClientMount` or `ClientWrite` for this access point | Check `efs_access_point_id` and the role's policy. |
| The mount hangs for about 30 s, then fails | TCP 2049 is blocked, or no mount target is in the runtime's Availability Zones | Fix the security groups or the subnets. |
| "Permission denied" when writing under `/mnt/efs` | The access point's POSIX user is not 1001:1001 | Use the install's access point (the pods' one). |
| The backend gets HTTP 401 from the agent | Token mismatch, or the backend predates its AgentCore change | Make both tokens equal; deploy a backend with the change. |
| The backend gets `AccessDeniedException` on `InvokeAgentRuntime` | The backend's role lacks the invoke permission | Set `backend_role_name`, or grant it yourself. |

## Sources

Provider findings (checked 2026-11-19):
- `hashicorp/aws` resource: [registry docs](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/bedrockagentcore_agent_runtime);
  [CHANGELOG](https://github.com/hashicorp/terraform-provider-aws/blob/main/CHANGELOG.md)
  (6.17.0 new resource, 6.46.0 `filesystem_configuration`, 6.68.0 `platform_version`);
  [schema in v6.73.0](https://github.com/hashicorp/terraform-provider-aws/blob/v6.73.0/internal/service/bedrockagentcore/agent_runtime.go)
  (`protocol_configuration` has only `server_protocol`; no hooks). 6.73.0 is the newest release
  (2026-11-11); the unreleased 6.74.0 has no AgentCore runtime change.
- `hashicorp/awscc` resource: [registry docs](https://registry.terraform.io/providers/hashicorp/awscc/latest/docs/resources/bedrockagentcore_runtime);
  [CHANGELOG](https://github.com/hashicorp/terraform-provider-awscc/blob/main/CHANGELOG.md)
  (1.57.0 new resource; 1.110.0 newest, 2026-11-11). awscc is generated from the CloudFormation
  schema, which already has `HooksConfiguration`; awscc 1.110.0 does not expose it yet.
- CloudFormation: [AWS::BedrockAgentCore::Runtime](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-bedrockagentcore-runtime.html)
  (`ProtocolConfiguration` is a string), and the live schema:
  `aws cloudformation describe-type --type RESOURCE --type-name AWS::BedrockAgentCore::Runtime --region us-west-2`.

AgentCore behaviour:
- [ProtocolConfiguration (API)](https://docs.aws.amazon.com/bedrock-agentcore-control/latest/APIReference/API_ProtocolConfiguration.html)
  and [serving port and invocation path](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/runtime-configure-invocation.html): HTTP default port 8080, path `/invocations`.
- [Platform versions](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/runtime-how-it-works.html#runtime-platform-versions): V1 READY in seconds; V2 health check within 120 s.
- [Lifecycle hooks](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/runtime-lifecycle-hooks.html): V2 only; `UpdateAgentRuntime` replaces the whole hook configuration.
- [Lifecycle settings](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/runtime-lifecycle-settings.html): 60 to 28800 s on microVMs; idle timeout not above the lifetime.
- [File systems](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/runtime-filesystem-configurations.html): EFS IAM policy, TCP 2049, mount paths.
- [VPC](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/agentcore-vpc.html): supported Availability Zones, service-linked role, VPC endpoints.
- [Execution role](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/runtime-permissions.html).
- [AWS CLI v2 CHANGELOG](https://github.com/aws/aws-cli/blob/v2/CHANGELOG.rst): 2.40.0 added `hooksConfiguration`.

Our own measurements are summarised in DUPLOAI-5601.
