locals {
  # Public ID of the management identity created once in ruduo.net.
  terraform_client_id = ""
}

provider "aws" {
  region              = "eu-north-1"
  allowed_account_ids = ["462432303731"]
}

data "aws_caller_identity" "current" {}

# Use the operator's AWS session on the Mac. No EC2 metadata or token file.
ephemeral "aws_sts_web_identity_token" "terraform" {
  audience          = ["api.tailscale.com/${local.terraform_client_id}"]
  signing_algorithm = "ES384"
  duration_seconds  = 300

  lifecycle {
    precondition {
      condition     = can(regex("^[A-Za-z0-9_-]+$", local.terraform_client_id))
      error_message = "Configure the public client ID of the ruduo.net Terraform OIDC identity first."
    }
    precondition {
      condition     = startswith(data.aws_caller_identity.current.arn, "arn:aws:sts::462432303731:assumed-role/admin-role/")
      error_message = "Use the TerraHorse infrastructure operator role."
    }
  }
}

provider "tailscale" {
  tailnet         = "ruduo.net"
  oauth_client_id = local.terraform_client_id
  identity_token  = ephemeral.aws_sts_web_identity_token.terraform.web_identity_token
}
