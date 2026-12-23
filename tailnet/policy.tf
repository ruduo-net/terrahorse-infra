data "tailscale_acl" "current" {}

locals {
  # Empty during discovery. Only adopt a snapshot reviewed by the operator.
  reviewed_policy_sha256 = ""
  manage_policy          = local.reviewed_policy_sha256 != ""
  policy_targets         = local.manage_policy ? toset(["ruduo"]) : toset([])

  # Insert the entries inside the existing HuJSON objects and arrays, preserving
  # comments and unrelated rules. The full ruduo.net template stays out of Git.
  fragment    = jsondecode(file("${path.module}/../docs/tailscale-deploy.hujson"))
  deploy_tags = toset([for name in local.deployments : "tag:terrahorse-${name}-deploy"])
  # Keep both sets of tags so cross-environment denial tests resolve their
  # destinations, even when only one environment is enrolled.
  sections = {
    tagOwners = local.fragment.tagOwners
    grants    = [for rule in local.fragment.grants : rule if contains(local.deploy_tags, one(rule.src))]
    ssh       = [for rule in local.fragment.ssh : rule if contains(local.deploy_tags, one(rule.src))]
    tests     = [for test in local.fragment.tests : test if contains(local.deploy_tags, test.src)]
    sshTests  = [for test in local.fragment.sshTests : test if contains(local.deploy_tags, test.src)]
  }
  entries = {
    for section, rules in local.sections :
    section => substr(jsonencode(rules), 1, length(jsonencode(rules)) - 2)
  }
  policy = local.manage_policy ? templatefile("${path.module}/ruduo.hujson.tftpl", local.entries) : data.tailscale_acl.current.hujson
}

import {
  for_each = local.policy_targets
  to       = tailscale_acl.policy[each.key]
  id       = "acl"
}

resource "tailscale_acl" "policy" {
  for_each = local.policy_targets

  acl                        = sensitive(local.policy)
  overwrite_existing_content = false
  reset_acl_on_destroy       = false

  lifecycle {
    prevent_destroy = true
    precondition {
      condition = contains(
        [local.reviewed_policy_sha256, sha256(local.policy)],
        sha256(data.tailscale_acl.current.hujson)
      )
      error_message = "The live ruduo.net policy changed. Review it and refresh the private template before applying."
    }
    precondition {
      condition     = alltrue([for entries in values(local.entries) : strcontains(local.policy, entries)])
      error_message = "Include all TerraHorse policy sections in the reviewed template."
    }
  }
}

output "policy_snapshot" {
  description = "Private HuJSON snapshot for initial review, captured before any policy update."
  value       = data.tailscale_acl.current.hujson
  sensitive   = true
}

output "policy_sha256" {
  value = sha256(data.tailscale_acl.current.hujson)
}
