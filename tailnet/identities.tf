locals {
  deployments = toset([])
}

data "aws_iam_outbound_web_identity_federation" "account" {}

data "aws_iam_role" "ec2" {
  for_each = local.deployments
  name     = "terrahorse-ec2-${each.key}"

  lifecycle {
    precondition {
      condition = local.manage_policy && alltrue([
        for suffix in ["host", "deploy"] :
        contains(keys(local.fragment.tagOwners), "tag:terrahorse-${each.key}-${suffix}")
      ])
      error_message = "Review the ruduo.net policy and select a deployment covered by its host and deploy tags."
    }
  }
}

resource "tailscale_federated_identity" "host" {
  for_each = local.deployments

  description = "TerraHorse${title(each.key)}Host"
  issuer      = data.aws_iam_outbound_web_identity_federation.account.issuer_identifier
  subject     = data.aws_iam_role.ec2[each.key].arn
  tags        = ["tag:terrahorse-${each.key}-host"]
  scopes      = ["auth_keys"]

  depends_on = [tailscale_acl.policy]
}

resource "tailscale_federated_identity" "runner" {
  for_each = local.deployments

  description = "TerraHorse${title(each.key)}Deploy"
  issuer      = "https://token.actions.githubusercontent.com"
  subject     = "repo:ruduo-net@166593019/terrahorse-web@1297533275:environment:aws-${each.key}"
  custom_claim_rules = {
    ref          = "refs/heads/main"
    workflow_ref = "ruduo-net/terrahorse-web/.github/workflows/ci-cd-aws.yaml@refs/heads/main"
  }
  tags   = ["tag:terrahorse-${each.key}-deploy"]
  scopes = ["auth_keys"]

  depends_on = [tailscale_acl.policy, data.aws_iam_role.ec2]
}

# Hand off public IDs without giving the AWS root access to tailnet state.
resource "aws_ssm_parameter" "clients" {
  for_each = local.deployments

  name = "/terrahorse/tailscale/${each.key}/clients"
  type = "String"
  value = jsonencode({
    host_client_id   = tailscale_federated_identity.host[each.key].id
    runner_client_id = tailscale_federated_identity.runner[each.key].id
  })
}
