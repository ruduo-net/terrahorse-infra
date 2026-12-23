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

run "disabled_by_default" {
  command = plan
  plan_options {
    target = [aws_ssm_association.tailscale]
  }

  assert {
    condition     = length(aws_iam_outbound_web_identity_federation.account) == 0 && length(aws_ssm_association.tailscale) == 0
    error_message = "Account and host changes must be opt-in."
  }
}

run "separate_host_and_runner" {
  command = plan
  plan_options {
    target = [aws_ssm_association.tailscale, github_actions_environment_variable.tailscale]
  }
  variables {
    enable_outbound_identity_federation = true
    tailscale_deployments = {
      dev = { host_client_id = "host-id", runner_client_id = "runner-id" }
    }
  }

  assert {
    condition = (
      length(aws_ssm_association.tailscale) == 1 &&
      one(one(aws_ssm_association.tailscale["dev"].targets).values) == "terrahorse-dev-host" &&
      github_actions_environment_variable.tailscale["dev"].environment == "aws-dev" &&
      github_actions_environment_variable.tailscale["dev"].value == "runner-id" &&
      strcontains(aws_ssm_document.tailscale["dev"].content, "host-id") &&
      !strcontains(aws_ssm_document.tailscale["dev"].content, "runner-id")
    )
    error_message = "Select only the configured ASG and keep the GitHub identity separate."
  }
}

run "retire_before_removing" {
  command = plan
  plan_options {
    target = [aws_ssm_association.tailscale, github_actions_environment_variable.tailscale]
  }
  variables {
    enable_outbound_identity_federation = true
    tailscale_deployments = {
      dev = { host_client_id = "host-id", runner_client_id = "runner-id", enabled = false }
    }
  }
  assert {
    condition = (
      length(aws_iam_role_policy.tailscale) == 0 &&
      length(github_actions_environment_variable.tailscale) == 0 &&
      strcontains(aws_ssm_document.tailscale["dev"].content, "enabled=false")
    )
    error_message = "Retirement must stop the host daemon and remove identity access."
  }
}

run "reject_shared_id" {
  command = plan
  plan_options {
    target = [aws_ssm_association.tailscale]
  }
  variables {
    enable_outbound_identity_federation = true
    tailscale_deployments = {
      dev  = { host_client_id = "dev-host", runner_client_id = "runner" }
      prod = { host_client_id = "prod-host", runner_client_id = "runner" }
    }
  }
  expect_failures = [var.tailscale_deployments]
}
