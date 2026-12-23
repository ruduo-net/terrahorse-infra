variable "enable_outbound_identity_federation" {
  description = "Enable the account-wide AWS token issuer. Keep enabled independently of host enrollment."
  type        = bool
  default     = false
  nullable    = false
}

resource "aws_iam_outbound_web_identity_federation" "account" {
  count = var.enable_outbound_identity_federation ? 1 : 0

  lifecycle {
    prevent_destroy = true
  }
}

output "outbound_identity_issuer" {
  value = one(aws_iam_outbound_web_identity_federation.account[*].issuer_identifier)
}

variable "tailscale_deployments" {
  description = "Public Tailscale federated client IDs per deployment, using Tailscale-generated audiences."
  type = map(object({
    host_client_id   = string
    runner_client_id = string
    enabled          = optional(bool, true)
  }))
  default  = {}
  nullable = false

  validation {
    condition = length(var.tailscale_deployments) == 0 || (
      var.enable_outbound_identity_federation &&
      alltrue([for name, clients in var.tailscale_deployments :
        contains(keys(local.ec2_environments), name) &&
        can(regex("^[A-Za-z0-9_-]+$", clients.host_client_id)) &&
        can(regex("^[A-Za-z0-9_-]+$", clients.runner_client_id))
      ])
    )
    error_message = "Enable the AWS issuer and use valid host and runner client IDs for existing deployments."
  }

  validation {
    condition = length(distinct(flatten([
      for clients in var.tailscale_deployments : [clients.host_client_id, clients.runner_client_id]
    ]))) == 2 * length(var.tailscale_deployments)
    error_message = "Each host and runner must use a separate federated identity."
  }
}

locals {
  tailscale_enabled = { for name, clients in var.tailscale_deployments : name => clients if clients.enabled }
}

data "aws_iam_policy_document" "tailscale" {
  for_each = local.tailscale_enabled

  statement {
    actions   = ["sts:GetWebIdentityToken"]
    resources = ["*"]

    condition {
      test     = "ForAllValues:StringEquals"
      variable = "sts:IdentityTokenAudience"
      values   = ["api.tailscale.com/${each.value.host_client_id}"]
    }

    condition {
      test     = "Null"
      variable = "sts:IdentityTokenAudience"
      values   = ["false"]
    }

    condition {
      test     = "NumericLessThanEquals"
      variable = "sts:DurationSeconds"
      values   = ["300"]
    }
  }
}

resource "aws_iam_role_policy" "tailscale" {
  for_each = local.tailscale_enabled

  name   = "${local.account_name}-tailscale-${each.key}"
  role   = aws_iam_role.ec2[each.key].id
  policy = data.aws_iam_policy_document.tailscale[each.key].json
}

# Apply the same enrollment to the running host and new members of its ASG.
resource "aws_ssm_document" "tailscale" {
  for_each = var.tailscale_deployments

  name            = "${local.account_name}-tailscale-${each.key}"
  document_type   = "Command"
  document_format = "YAML"
  content = yamlencode({
    schemaVersion = "2.2"
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "configureHost"
      inputs = {
        timeoutSeconds = "900"
        runCommand = [
          "#!/bin/bash",
          "export AWS_REGION='${data.aws_region.current.region}'",
          "role_prefix='arn:aws:sts::${data.aws_caller_identity.current.account_id}:assumed-role/${aws_iam_role.ec2[each.key].name}/'",
          "host_name='${local.ec2_environments[each.key].name}'",
          "client_id='${each.value.host_client_id}'",
          "enabled=${each.value.enabled}",
          "deploy_shell='${filebase64("${path.module}/tailscale/deploy-shell.sh")}'",
          file("${path.module}/tailscale/enroll.sh"),
        ]
      }
    }]
  })
}

resource "aws_ssm_association" "tailscale" {
  for_each = var.tailscale_deployments

  name             = aws_ssm_document.tailscale[each.key].name
  document_version = aws_ssm_document.tailscale[each.key].latest_version

  targets {
    key    = "tag:Name"
    values = [local.ec2_environments[each.key].name]
  }

  depends_on = [aws_iam_outbound_web_identity_federation.account, aws_iam_role_policy.tailscale]
}

resource "github_actions_environment_variable" "tailscale" {
  for_each = local.tailscale_enabled

  repository    = local.github_repository
  environment   = github_repository_environment.terrahorse-web["aws-${each.key}"].environment
  variable_name = "TAILSCALE_CLIENT_ID"
  value         = each.value.runner_client_id
}
