locals {
  github_owner                     = "ruduo-net"
  github_owner_id                  = 166593019
  github_repository                = "terrahorse-web"
  github_repository_id             = 1297533275
  github_infrastructure_repository = "terrahorse-infra"
  github_oidc_subject_prefix       = "repo:${local.github_owner}@${local.github_owner_id}/${local.github_repository}@${local.github_repository_id}"

  github_repository_variables = {
    AWS_BUILD_ROLE_ARN  = aws_iam_role.github-actions.arn
    PROD_DEPLOY_ENABLED = "false"
  }

  github_environment_secret_names = {
    "aws-dev" = [
      "COMMERCE_EVENT_HMAC_KEY",
      "MONTONIO_ACCESS_KEY",
      "MONTONIO_SECRET_KEY",
      "CLOUDFLARED_TUNNEL_TOKEN",
      "POSTGRES_PASSWORD",
      "SECRET_KEY",
      "RSA_PRIVATE_KEY",
      "EMAIL_URL",
      "OPENAI_API_KEY",
      "EDITOR_GITHUB_TOKEN",
    ]
    "aws-prod" = [
      "SALEOR_COMMERCE_APP_TOKEN",
      "COMMERCE_EVENT_HMAC_KEY",
      "MONTONIO_ACCESS_KEY",
      "MONTONIO_SECRET_KEY",
      "CLOUDFLARED_TUNNEL_TOKEN",
      "POSTGRES_PASSWORD",
      "SECRET_KEY",
      "RSA_PRIVATE_KEY",
      "EMAIL_URL",
    ]
  }

  github_environments = setunion(
    toset(keys(local.deployment_environment_config)),
    toset(keys(local.github_environment_secret_names)),
  )

  github_workflow_variable_names = [
    "AWS_DEPLOY_ROLE_ARN",
    "EC2_DEPLOYER",
    "NUXT_PUBLIC_SITE_URL",
    "NUXT_PUBLIC_PRODUCT_EDITOR_URL",
    "SALEOR_CHANNEL",
    "SALEOR_PUBLIC_URL",
    "SALEOR_DASHBOARD_URL",
  ]

  github_variable_keys = merge([
    for environment, variables in local.deployment_environment_config : {
      for name, value in merge(variables, { EC2_DEPLOYER = "kamal" }) : "${environment}:${name}" => {
        environment = environment
        name        = name
        value       = value
      } if contains(local.github_workflow_variable_names, name)
    }
  ]...)

  github_secret_keys = merge([
    for environment, names in local.github_environment_secret_names : {
      for name in names : "${environment}:${name}" => {
        environment = environment
        name        = name
      }
    }
  ]...)
}
