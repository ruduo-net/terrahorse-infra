locals {
  storefront_site_urls = {
    for environment, hostname in local.cloudflare_tunnel_hostnames : environment => "https://${hostname}"
  }

  storefront_config = {
    dev = {
      NUXT_PUBLIC_SITE_URL                   = local.storefront_site_urls["dev"]
      SALEOR_API_URL                         = "https://api:8443/graphql/"
      SALEOR_OPERATOR_API_URL                = "https://api:8443/graphql/"
      INVOICE_S3_BUCKET                      = aws_s3_bucket.invoice["dev"].bucket
      SHIPMENT_OPERATOR_PUBLIC_URL           = local.storefront_site_urls["dev"]
      SALEOR_CHANNEL                         = "terrahorse-eur"
      SALEOR_STOCK_AVAILABILITY_MODE         = "channel-aggregate"
      SALEOR_STOCK_COUNTRY_CODE              = "LT"
      LOG_LEVEL                              = "info"
      SALEOR_PAYMENT_GATEWAY_ID              = "terrahorse.local-commerce"
      SALEOR_PAYMENT_APP_ID                  = "QXBwOjI="
      MONTONIO_SHIPPING_API_URL              = "https://sandbox-shipping.montonio.com"
      MONTONIO_PAYMENTS_API_URL              = "https://sandbox-stargate.montonio.com/api"
      SALEOR_VENIPAK_PARCEL_LOCKER_METHOD_ID = "U2hpcHBpbmdNZXRob2Q6Mg=="
      SALEOR_VENIPAK_COURIER_METHOD_ID       = "U2hpcHBpbmdNZXRob2Q6Mw=="
      SALEOR_PUBLIC_URL                      = "https://api-dev.terrahorse.lt"
      SALEOR_DASHBOARD_URL                   = "https://dashboard-dev.terrahorse.lt/"
      SALEOR_DASHBOARD_API_URL               = "https://api-dev.terrahorse.lt/graphql/"
      SALEOR_ALLOWED_HOSTS                   = "localhost,127.0.0.1,api,dev.terrahorse.lt,api-dev.terrahorse.lt"
      SALEOR_ALLOWED_CLIENT_HOSTS            = "localhost,127.0.0.1,dev.terrahorse.lt,api-dev.terrahorse.lt,dashboard-dev.terrahorse.lt"
      DEFAULT_FROM_EMAIL                     = "info@terrahorse.lt"
      EMAIL_FROM_NAME                        = "TerraHorse"
      AWS_DEPLOY_ROLE_ARN                    = aws_iam_role.github-actions-deploy["dev"].arn
    }
    prod = {
      NUXT_PUBLIC_SITE_URL                   = local.storefront_site_urls["prod"]
      SALEOR_API_URL                         = "https://api:8443/graphql/"
      SALEOR_CHANNEL                         = "terrahorse-eur"
      SALEOR_STOCK_AVAILABILITY_MODE         = "channel-aggregate"
      SALEOR_STOCK_COUNTRY_CODE              = "LT"
      LOG_LEVEL                              = "info"
      SALEOR_PAYMENT_GATEWAY_ID              = "terrahorse.local-commerce"
      SALEOR_PAYMENT_APP_ID                  = "QXBwOjI="
      MONTONIO_SHIPPING_API_URL              = "https://sandbox-shipping.montonio.com"
      MONTONIO_PAYMENTS_API_URL              = "https://stargate.montonio.com/api"
      SALEOR_VENIPAK_PARCEL_LOCKER_METHOD_ID = "U2hpcHBpbmdNZXRob2Q6Mg=="
      SALEOR_VENIPAK_COURIER_METHOD_ID       = "U2hpcHBpbmdNZXRob2Q6Mw=="
      SALEOR_PUBLIC_URL                      = "https://api.terrahorse.lt"
      SALEOR_DASHBOARD_URL                   = "https://dashboard.terrahorse.lt/"
      SALEOR_DASHBOARD_API_URL               = "https://api.terrahorse.lt/graphql/"
      SALEOR_ALLOWED_HOSTS                   = "localhost,127.0.0.1,api,terrahorse.lt,api.terrahorse.lt"
      SALEOR_ALLOWED_CLIENT_HOSTS            = "localhost,127.0.0.1,terrahorse.lt,dashboard.terrahorse.lt"
      DEFAULT_FROM_EMAIL                     = "info@terrahorse.lt"
      EMAIL_FROM_NAME                        = "TerraHorse"
      AWS_DEPLOY_ROLE_ARN                    = aws_iam_role.github-actions-deploy["prod"].arn
    }
  }

  deployment_environment_config = {
    for environment, config in local.storefront_config : "aws-${environment}" => merge(config,
      contains(keys(local.cloudflare_editor_hostnames), environment) ? {
        NUXT_PUBLIC_PRODUCT_EDITOR_URL            = "https://${local.cloudflare_editor_hostnames[environment]}"
        NUXT_PUBLIC_PRODUCT_EDITOR_STOREFRONT_URL = config.NUXT_PUBLIC_SITE_URL
        NUXT_PUBLIC_SALEOR_API_URL                = config.SALEOR_DASHBOARD_API_URL
        SALEOR_EDITOR_API_URL                     = config.SALEOR_API_URL
        SALEOR_ALLOWED_CLIENT_HOSTS               = "${config.SALEOR_ALLOWED_CLIENT_HOSTS},${local.cloudflare_editor_hostnames[environment]}"
        OPENAI_PRODUCT_EDITOR_MODEL               = "gpt-6-astra"
        EDITOR_GITHUB_REPOSITORY                  = "${local.github_owner}/${local.github_repository}"
        EDITOR_CODEX_LOGIN                        = "chatgpt-codex-connector"
      } : {}
    )
  }

  # Keep the SSM payload compatible with existing Kamal hosts.
  ec2_runtime_config = {
    for environment, config in local.deployment_environment_config : environment => merge(config, {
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
