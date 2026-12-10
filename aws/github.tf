provider "github" {
  owner = local.github_owner
}

locals {
  github_repositories = toset([local.github_repository, local.github_infrastructure_repository])
}

import {
  for_each = local.github_repositories
  to       = github_repository.terrahorse[each.key]
  id       = each.key
}

resource "github_repository" "terrahorse" {
  for_each = local.github_repositories

  name                   = each.key
  delete_branch_on_merge = true

  lifecycle {
    prevent_destroy = true

    # These settings are managed in GitHub. Keep their live values when
    # reconciling branch cleanup, including settings with provider defaults.
    ignore_changes = [
      allow_auto_merge,
      allow_merge_commit,
      allow_rebase_merge,
      allow_squash_merge,
      allow_update_branch,
      archived,
      description,
      has_discussions,
      has_downloads,
      has_issues,
      has_projects,
      has_wiki,
      homepage_url,
      is_template,
      merge_commit_message,
      merge_commit_title,
      pages,
      squash_merge_commit_message,
      squash_merge_commit_title,
      template,
    ]
  }
}

resource "github_repository_environment" "terrahorse-web" {
  for_each = local.github_environments

  repository  = local.github_repository
  environment = each.key

  dynamic "deployment_branch_policy" {
    for_each = each.key == "aws-prod" ? [true] : []

    content {
      protected_branches     = true
      custom_branch_policies = false
    }
  }
}

resource "github_branch_protection" "terrahorse-web-main" {
  repository_id  = local.github_repository
  pattern        = "main"
  enforce_admins = true

  required_status_checks {
    strict = true
    contexts = [
      "Application",
      "Runtime image",
    ]
  }
}

resource "github_branch_protection" "terrahorse-infra-main" {
  repository_id  = local.github_infrastructure_repository
  pattern        = "main"
  enforce_admins = true

  required_status_checks {
    strict = true
    contexts = [
      "syntax",
      "validate",
    ]
  }
}

resource "github_actions_variable" "terrahorse-web" {
  for_each = local.github_repository_variables

  repository    = local.github_repository
  variable_name = each.key
  value         = each.value
}

resource "github_actions_environment_variable" "terrahorse-web" {
  for_each = local.github_variable_keys

  repository    = local.github_repository
  environment   = github_repository_environment.terrahorse-web[each.value.environment].environment
  variable_name = each.value.name
  value         = each.value.value
}

resource "github_actions_environment_secret" "terrahorse-web" {
  for_each = {
    for key, value in local.github_secret_keys : key => value
    if value.name == "CLOUDFLARED_TUNNEL_TOKEN"
  }

  repository  = local.github_repository
  environment = github_repository_environment.terrahorse-web[each.value.environment].environment
  secret_name = each.value.name
  value       = data.cloudflare_zero_trust_tunnel_cloudflared_token.terrahorse[trimprefix(each.value.environment, "aws-")].token
}
