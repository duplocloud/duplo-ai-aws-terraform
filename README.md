# duplo-ai-aws-terraform

DuploCloud AI is [DuploCloud](https://duplocloud.com)'s AI agent platform for DevOps: AI agents work tickets alongside
your team, with a web interface and optional Slack integration. This repository is the OpenTofu / Terraform code
that deploys DuploCloud AI into your own AWS account: a VPC, an EKS cluster, EFS and S3 storage, an HTTPS certificate
with DNS, the cluster add-ons, and the DuploCloud AI Helm release.

Every layer can be **created** or can **adopt** something you already have (an existing VPC, cluster,
file system, bucket or certificate). Adopted resources are read, never modified. So the same code serves a
greenfield account and an account with an established platform.

You can use this repository on its own. DuploCloud's managed deployment tooling also uses this repository and
pins tagged releases.

## Layout

```
platform/     root 1: everything created through the AWS API (state: platform.tfstate)
app/          root 2: everything created through the Kubernetes API (state: app.tfstate)
agentcore/    optional root 3: the agent on Amazon Bedrock AgentCore (state: agentcore.tfstate)
modules/
  vpc/        network layer      public and private subnets in three zones, NAT gateway
  eks/        cluster layer      EKS cluster, managed node group, OIDC provider, cluster-admin access entry
  efs/        efs layer          encrypted EFS file system with mount targets in the private subnets
  s3/         buckets layer      app-data and user-data buckets, encrypted, no public access
  dns/        dns layer          ACM certificate, optional Route 53 records
  addons/     addons layer       AWS Load Balancer Controller, EFS CSI driver, external-dns, storage classes (gp3 is the cluster default)
  helpdesk/   helpdesk layer     namespace, IAM roles for service accounts, the DuploCloud AI Helm release
  agentcore/  agentcore root     AgentCore runtime, its execution role, optional ECR mirror of quay.io
```

`platform` and `app` are separate roots because the `app` root configures the Helm and Kubernetes providers from a cluster
that must already exist. Apply `platform` first, then `app`. The `app` root reads the platform outputs
from the platform state with `terraform_remote_state`.

## Requirements

- OpenTofu 1.10 or later (S3 native state locking). Terraform 1.10+ also works but is not tested here.
- AWS credentials with administrator access in the target account. For an adopted cluster, the credentials
  must have cluster-admin on it.
- An S3 bucket for state.
- A DuploCloud AI license token (passed as `secrets.licensing_token`).
- Amazon Bedrock model access in the deployment region for the Anthropic Claude models DuploCloud AI uses.

## Helm chart

The `app` root installs the DuploCloud AI Helm chart, which is published as `oci://quay.io/duplocloud/duplo-ai`,
at the version set by `helpdesk.values.chart_version`. The chart's source is at
[github.com/duplocloud/duplo-ai-helm](https://github.com/duplocloud/duplo-ai-helm).

## Anthropic's use case form

Anthropic requires a use case form once per AWS account (or once at the Organization's management account) before
its Claude models answer in Amazon Bedrock. When `helpdesk.values.use_case_company_name` is set, the `app` root
submits it with `aws_bedrock_use_case_for_model_access` (AWS provider 6.73 or later), from these `helpdesk.values`:

| Key | Default | Form field |
|---|---|---|
| `use_case_company_name` | `""` (form not submitted) | `companyName` |
| `use_case_company_website` | `""` | `companyWebsite`; must look like `https://example.com`. Required with a company name |
| `use_case_industry` | `""` | `industryOption`, such as `Technology`. Required with a company name |
| `use_case_description` | a description of DuploCloud AI's use | `useCases` |
| `use_case_intended_users` | `"0"` (your own employees) | `intendedUsers` |
| `bedrock_use_case_on_file` | `false` | Set by Cloud Setup when the account already has a form; the form is then not submitted |

The details are submitted to AWS from your account. AWS keeps one form per account: it refuses a different one, and
a form can't be changed or deleted (`destroy` only removes it from the state). The data source fails when an account
has no form, so this repo can't detect one by itself. Cloud Setup reads the account's form before planning and sets
`bedrock_use_case_on_file`, except for the form this deployment submitted (it is in this deployment's state), which stays
managed. The Helm release waits for the form, so the chart's first-run model check runs after it is submitted. Later changes to these values are ignored, since AWS can't change a submitted form. Outside Cloud Setup, set
`bedrock_use_case_on_file` to `true` when the account already has a form. Applying the
form needs `bedrock:PutUseCaseForModelAccess` (and `bedrock:GetUseCaseForModelAccess` to read it back).

## Inputs

Both roots take one object per layer:

```hcl
network = {
  mode     = "create"        # or "existing"
  values   = { ... }         # optional module arguments, by variable name
  provides = { ... }         # for "existing": the adopted resource's identifiers
}
```

With `mode = "create"` the layer's module runs, with `values` overriding its defaults. Every module
variable has a sensible default, so `values = {}` works. With an adopt mode, the module is not
instantiated and the root uses `provides` instead.

| Layer | Root | Modes | `provides` for adopt modes |
|---|---|---|---|
| `network` | platform | `create`, `existing` | `vpc_id`, `private_subnet_ids`, `public_subnet_ids` |
| `cluster` | platform | `create`, `existing` | `cluster_name`, `cluster_endpoint`, `cluster_ca_certificate`, `oidc_provider_arn`, `oidc_provider_url`, `node_sg_id`, `cluster_sg_id`, `node_role_name`, optional `alb_sg_id`, optional `node_sg_ids` (the nodes' own security groups, for self-managed or classic nodes; allowed NFS to a created EFS) |
| `efs` | platform | `create`, `existing` | `efs_id` |
| `buckets` | platform | `create`, `existing` | `bucket_name`, `bucket_arn`, optional `userdata_bucket_name`, `userdata_bucket_arn` |
| `dns` | platform | `route53` (certificate + Route 53 records, `values.route53_zone_name`), `certificate` (existing ACM certificate), `external` (certificate only; you create the DNS records) | `certificate_arn` (for `certificate`) |
| `addons` | app | `create` (switch off any add-on the cluster already runs with `values.install_alb_controller`, `install_efs_csi`, `install_ebs_csi`, `install_external_dns`, `create_efs_storage_class`, `create_gp3_storage_class`; all default `true`; turning one off after an apply uninstalls it; `gp3_storage_class_default = false` keeps `gp3` but not as the default class, for a cluster that has another default), `existing` | none |
| `helpdesk` | app | `create` | none |

Other inputs:

- `deployment` (both roots): `{ name, region, host, xterm_host, account_id }`. `host` and `xterm_host` are
  the DuploCloud AI hostnames.
- `state` (app root): `{ bucket, region, platform_key }`, where the platform state lives.
- `secrets` (app root, sensitive map): `licensing_token`, and depending on the login method
  `local_admin_password`, `google_client_secret` or `microsoft_client_secret`; optional `slack_app_token`,
  `slack_bot_token`. Pass it as `TF_VAR_secrets` so it never lands in a file.
- `common_tags` (both roots): tags for every resource.
- `kube_login` (app root): `eks_auth` (default) or `kubeconfig`. With `eks_auth` the Kubernetes and Helm
  providers use an `aws_eks_cluster_auth` token, which EKS accepts for 15 minutes after the plan reads it. With
  `kubeconfig` they read credentials from the kubeconfig in `KUBE_CONFIG_PATH`, for automation that keeps a fresh
  token in a `tokenFile` during long applies.

Every AWS resource also gets three default tags from the provider: `duplocloud:deployment = <deployment.name>`,
`duplocloud:managed-by = cloud-deployment-agent` and `aws-apn-id-128329325849 = pc:5zoftfcthv6ktd7p523l4zrkl`.
The `managed-by` value is fixed and identifies resources created by this code, whoever runs it; it does not mean
DuploCloud manages your account. The `aws-apn-id-*` tag is AWS's Partner Revenue Measurement tag, which attributes
these resources to DuploCloud as an AWS partner.

The module variables (`modules/*/variables.tf`) are the full list of `values` each layer accepts, with
descriptions and defaults.

## Usage

Greenfield example inputs are in [`examples/greenfield/`](examples/greenfield/).

```bash
# 1. platform
cd platform
cat > backend.hcl <<EOF
bucket       = "my-tofu-state"
key          = "helpdesk/platform.tfstate"
region       = "us-east-1"
encrypt      = true
use_lockfile = true
EOF
tofu init -backend-config=backend.hcl
tofu plan  -var-file=../examples/greenfield/platform.tfvars.json -out=platform.tfplan
tofu apply platform.tfplan

# 2. if dns mode is "external": create the certificate validation records shown in the
#    certificate_validation_records output and wait until the ACM certificate is ISSUED

# 3. app
cd ../app
sed 's/platform.tfstate/app.tfstate/' ../platform/backend.hcl > backend.hcl
tofu init -backend-config=backend.hcl
export TF_VAR_secrets='{"licensing_token":"...","local_admin_password":"..."}'
tofu plan  -var-file=../examples/greenfield/app.tfvars.json -out=app.tfplan
tofu apply app.tfplan
tofu output helpdesk_url
```

Destroy in the reverse order: `agentcore` (if applied), then `app`, then `platform`. Adopted resources are left untouched.

## Optional: Amazon Bedrock AgentCore

The `agentcore` root runs the DuploCloud AI agent on Amazon Bedrock AgentCore Runtime: AWS runs the agent image in
one microVM (a small virtual machine) per ticket. It is off unless you apply this root. The `platform` and `app` roots
do not change, and the agent pod keeps running.

The root creates the AgentCore runtime and its IAM execution role, an ECR pull-through cache rule for quay.io (AgentCore
pulls images only from ECR), and an inline policy on the backend's IAM role that allows only
`bedrock-agentcore:InvokeAgentRuntime` on this runtime. It reads the private subnets, the node security group and the
cluster from the platform state. From the cluster it reads the backend volume's EFS access point and the agent token
(the chart's Secret `<fullname>-secrets`, key `CCA_API_AUTH_TOKEN`). Its inputs are in `agentcore/variables.tf`.

Before you apply it:

- Apply the `platform` and `app` roots.
- Where OpenTofu runs, install bash and the AWS CLI 2.40 or later, signed in to the deployment's account (or set
  `aws_cli_profile`). The root uses the CLI for runtime settings that no provider can set yet.
- The runtime must be in the same AWS account as the DuploCloud AI backend. The root uses the deployment's account
  and Region.
- AgentCore needs support in the backend, the portal and the agent. Use a DuploCloud AI release that has it, and set
  `agent_image_tag` to the agent of that release.
- AgentCore does not support every Availability Zone
  ([list](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/agentcore-vpc.html#agentcore-supported-azs)).
  If a private subnet is in another zone, set `subnet_ids` to the private subnets in supported zones. In us-east-1
  those are `use1-az1`, `use1-az2` and `use1-az4` (not `use1-az6`: the first step creates the runtime on platform V1).
- The quay.io mirror rule is shared by the whole account and Region. If another install already created it, set
  `create_quay_mirror` to `false` (and `quay_mirror_prefix` to its prefix).

```bash
cd agentcore
sed 's/platform.tfstate/agentcore.tfstate/' ../platform/backend.hcl > backend.hcl
tofu init -backend-config=backend.hcl
tofu plan  -var-file=../examples/greenfield/agentcore.tfvars.json -out=agentcore.tfplan
tofu apply agentcore.tfplan
tofu output -raw runtime_arn
```

The first apply takes several minutes. Then, in DuploCloud AI, open Admin > Agent SDKs, add or edit the agent, choose
the connection type Amazon Bedrock AgentCore, and enter `runtime_arn` as its Runtime ARN. Destroy this root before
`app`. [`modules/agentcore/README.md`](modules/agentcore/README.md) has the details and troubleshooting.

## Outputs

`platform`: network, cluster, storage and certificate identifiers (`vpc_id`, `cluster_name`,
`cluster_endpoint`, `efs_id`, `bucket_name`, `certificate_arn`, `certificate_validation_records`,
`dns_mode`, and more; see `platform/outputs.tf`). `app`: `helpdesk_url`, `load_balancer_hostname`,
`dns_records` (the records to create when DNS is external), `llm_bedrock_role_arn` (the role behind the
Bedrock LLM provider that first-run setup creates), and the sensitive `secrets` and `generated`.

## Security

- Secrets enter only through the sensitive `secrets` variable. Nothing is written to local files, and Helm
  values are passed in memory.
- The JWT shared secret and the MongoDB root password are generated (`random_password`) and kept in state.
  Protect the state bucket accordingly (encryption, versioning, restricted access).
- The `agentcore` root reads the Helpdesk's Secret from the cluster. Its state and its saved plan hold every key of
  that Secret, so protect the state in the same way and delete the plan file after the apply.
- Provider versions and checksums are pinned by the committed `.terraform.lock.hcl` in each root.
- **Adopted resources are never modified.** With `cluster.mode = "existing"`, the `addons` layer does not
  attach anything to the cluster's node role (the platform output `node_role_managed` is `false`). The Helpdesk
  pods get their AWS access from their own IAM roles for service accounts (`modules/helpdesk`): the backend
  (bucket access and `sts:AssumeRole` into the cloud provider roles it is given), the agent (Bedrock) and the
  Bedrock subscription job. A separate `<cluster>-helpdesk-llm-bedrock-role` (Bedrock only) trusts just the backend's
  role: the backend assumes it each ticket turn for the Bedrock LLM provider and hands the agent short-lived keys.
- On a cluster this repo creates, only the service accounts in `cluster.values.node_role_web_identity_subjects`
  (default `system:serviceaccount:helpdesk:*`, the Helpdesk namespace) can assume the node role through the
  cluster's OIDC provider; `[]` removes that trust. If you install Helpdesk into another namespace, list it here.
- The cluster API has a public endpoint (OpenTofu runs the app root's Helm and Kubernetes providers from
  outside the VPC). Restrict it with `cluster.values.endpoint_public_access_cidrs`, including the addresses
  OpenTofu runs from, or turn it off with `endpoint_public_access = false` when OpenTofu runs inside the VPC.

To report a vulnerability, see [SECURITY.md](SECURITY.md). Please do not open a public issue.

## Tests

```bash
cd platform && tofu init -backend=false && tofu test
cd ../app   && tofu init -backend=false && tofu test
cd ../agentcore && tofu init -backend=false && tofu test
```

The tests use mock providers and cover every layer mode; they need no AWS account. CI also runs
`tofu fmt -check` and `tflint --recursive`.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Changes must keep existing deployments upgradeable; the rules are
listed there.

## License

The code in this repository is licensed under the [Apache License 2.0](LICENSE). The DuploCloud container images it
deploys are not: they are licensed under the DuploCloud Terms of Service, which you accept in the DuploCloud console
when you get a license token (published at <https://duplocloud.com/legal/terms-of-service/>). Third-party
charts, images and providers keep their own licenses. See [TERMS.md](TERMS.md) and [NOTICE](NOTICE) for the full breakdown and
[PRIVACY.md](PRIVACY.md) for what the platform sends to DuploCloud.
