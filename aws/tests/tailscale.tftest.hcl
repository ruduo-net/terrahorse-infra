mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
}
mock_provider "github" {}
mock_provider "cloudflare" {}
mock_provider "random" {}

variables {
  cloudflare_api_token  = "fixture"
  cloudflare_account_id = "00000000000000000000000000000000"
}

run "account_issuer_and_selected_deployments" {
  command = plan
  plan_options {
    target = [
      aws_iam_outbound_web_identity_federation.account,
      aws_ssm_association.tailscale,
      github_actions_environment_variable.tailscale,
    ]
  }

  assert {
    condition     = length(aws_iam_outbound_web_identity_federation.account) == 1
    error_message = "The account issuer must remain enabled independently of enrollment."
  }

  assert {
    condition = (
      keys(aws_ssm_association.tailscale) == keys(local.tailscale_deployments) &&
      alltrue([for name, clients in local.tailscale_deployments :
        one(one(aws_ssm_association.tailscale[name].targets).values) == "terrahorse-${name}-host" &&
        strcontains(aws_ssm_document.tailscale[name].content, "client_id='${clients.host_client_id}'") &&
        strcontains(aws_ssm_document.tailscale[name].content, "enabled=${clients.enabled}")
      ])
    )
    error_message = "Target each selected host with its own enrollment or retirement document."
  }

  assert {
    condition = alltrue([for name in keys(local.ec2_environments) :
      try(local.tailscale_deployments[name].enabled, false) ? (
        contains(keys(aws_iam_role_policy.tailscale), name) &&
        github_actions_environment_variable.tailscale[name].environment == "aws-${name}" &&
        github_actions_environment_variable.tailscale[name].value == local.tailscale_deployments[name].runner_client_id
        ) : (
        !contains(keys(aws_iam_role_policy.tailscale), name) &&
        !contains(keys(github_actions_environment_variable.tailscale), name)
      )
    ])
    error_message = "Only active deployments receive a host policy and their own runner identity."
  }
}
