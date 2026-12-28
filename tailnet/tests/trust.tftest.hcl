mock_provider "aws" {
  mock_data "aws_iam_outbound_web_identity_federation" {
    defaults = { issuer_identifier = "https://issuer.example.com" }
  }
  override_data {
    target = data.aws_iam_role.ec2["dev"]
    values = { arn = "arn:aws:iam::462432303731:role/terrahorse-ec2-dev" }
  }
  override_data {
    target = data.aws_iam_role.ec2["prod"]
    values = { arn = "arn:aws:iam::462432303731:role/terrahorse-ec2-prod" }
  }
}

mock_provider "tailscale" {
  mock_data "tailscale_acl" {
    defaults = { hujson = "{\"tagOwners\":{\"tag:terrahorse-terraform\":[]}}" }
  }
  override_resource {
    target = tailscale_acl.policy["ruduo"]
    values = { id = "acl", acl = "{\"tagOwners\":{\"tag:terrahorse-terraform\":[]}}" }
  }
}

run "trusted_deployments" {
  command = plan

  assert {
    condition = (
      length(tailscale_acl.policy) == (local.manage_policy ? 1 : 0) &&
      toset(keys(aws_ssm_parameter.clients)) == local.deployments &&
      toset(keys(tailscale_federated_identity.host)) == local.deployments &&
      toset(keys(tailscale_federated_identity.runner)) == local.deployments
    )
    error_message = "Discovery must be read only. Publish IDs only for selected deployments."
  }
  assert {
    condition = (
      length(local.sections.grants) == length(local.deployments) &&
      length(local.sections.ssh) == length(local.deployments) &&
      length(local.sections.tests) == length(local.deployments) &&
      length(local.sections.sshTests) == 2 * length(local.deployments) &&
      alltrue([for name in local.deployments :
        contains(local.sections.grants, {
          src = ["tag:terrahorse-${name}-deploy"], dst = ["tag:terrahorse-${name}-host"], ip = ["tcp:22"]
          }) && contains(local.sections.ssh, {
          src   = ["tag:terrahorse-${name}-deploy"], dst = ["tag:terrahorse-${name}-host"],
          users = ["th-deploy"], action = "accept"
        })
      ])
    )
    error_message = "Allow only matching SSH pairs for selected deployments and retain their policy tests."
  }
  assert {
    condition = alltrue([for name, host in tailscale_federated_identity.host :
      host.issuer == "https://issuer.example.com" &&
      host.subject == "arn:aws:iam::462432303731:role/terrahorse-ec2-${name}" &&
      one(host.scopes) == "auth_keys" && one(host.tags) == "tag:terrahorse-${name}-host" &&
      aws_ssm_parameter.clients[name].name == "/terrahorse/tailscale/${name}/clients" &&
      aws_ssm_parameter.clients[name].type == "String"
    ])
    error_message = "Each host must trust only its own EC2 role and receive only its host tag."
  }
  assert {
    condition = alltrue([for name, job in tailscale_federated_identity.runner :
      job.issuer == "https://token.actions.githubusercontent.com" &&
      job.subject == "repo:ruduo-net@166593019/terrahorse-web@1297533275:environment:aws-${name}" &&
      job.custom_claim_rules.ref == "refs/heads/main" &&
      job.custom_claim_rules.workflow_ref == "ruduo-net/terrahorse-web/.github/workflows/ci-cd-aws.yaml@refs/heads/main" &&
      one(job.scopes) == "auth_keys" && one(job.tags) == "tag:terrahorse-${name}-deploy"
    ])
    error_message = "Only the protected main workflow may obtain the matching deployment tag."
  }
}
