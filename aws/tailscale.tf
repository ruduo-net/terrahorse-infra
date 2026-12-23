locals {
  # The account issuer must outlive individual Tailscale deployments.
  enable_outbound_identity_federation = true

  # Add public host and runner client IDs after configuring trust in Tailscale.
  tailscale_deployments = {}

  tailscale_enabled = { for name, clients in local.tailscale_deployments : name => clients if clients.enabled }
  tailscale_client_ids = flatten([
    for clients in local.tailscale_deployments : [clients.host_client_id, clients.runner_client_id]
  ])
}

resource "aws_iam_outbound_web_identity_federation" "account" {
  count = local.enable_outbound_identity_federation ? 1 : 0

  lifecycle {
    prevent_destroy = true
  }
}

output "outbound_identity_issuer" {
  value = one(aws_iam_outbound_web_identity_federation.account[*].issuer_identifier)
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
  for_each = local.tailscale_deployments

  lifecycle {
    precondition {
      condition = (
        local.enable_outbound_identity_federation &&
        contains(keys(local.ec2_environments), each.key) &&
        contains([true, false], each.value.enabled) &&
        can(regex("^[A-Za-z0-9_-]+$", each.value.host_client_id)) &&
        can(regex("^[A-Za-z0-9_-]+$", each.value.runner_client_id))
      )
      error_message = "Use an existing deployment with federation enabled, a boolean enabled flag and valid public client IDs."
    }

    precondition {
      condition     = length(distinct(local.tailscale_client_ids)) == length(local.tailscale_client_ids)
      error_message = "Each host and runner must use a separate federated identity."
    }
  }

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
  for_each = local.tailscale_deployments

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
