locals {
  # Keep the SSM payload compatible with existing Kamal hosts.
  ec2_runtime_config = {
    for environment, config in local.github_environment_variables : environment => merge(config, {
      NUXT_PUBLIC_I18N_BASE_URL = config.NUXT_PUBLIC_SITE_URL
      SALEOR_STOREFRONT_URL     = config.NUXT_PUBLIC_SITE_URL
      PAYMENT_CALLBACK_ORIGIN   = lookup(config, "PAYMENT_CALLBACK_ORIGIN", config.NUXT_PUBLIC_SITE_URL)
    })
  }
}

resource "aws_ssm_parameter" "ec2-runtime-config" {
  for_each = local.ec2_runtime_config

  name        = "/terrahorse/${trimprefix(each.key, "aws-")}/ec2/config"
  description = "Non-secret TerraHorse EC2 runtime configuration for ${each.key}"
  type        = "String"
  value       = jsonencode(each.value)

  tags = {
    Name        = "/terrahorse/${trimprefix(each.key, "aws-")}/ec2/config"
    Environment = trimprefix(each.key, "aws-")
  }
}
