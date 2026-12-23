terraform {
  required_version = ">= 1.15"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.58"
    }
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.30.0"
    }
  }

  backend "s3" {
    bucket              = "terraform-state-462432303731-eu-north-1"
    key                 = "terrahorse-infra/tailnet/terraform.tfstate"
    region              = "eu-north-1"
    allowed_account_ids = ["462432303731"]
    encrypt             = true
    use_lockfile        = true
  }
}
