variable "montonio_shipping_store_ids" {
  description = "Montonio store UUID by deployment. Omit a deployment to leave automatic tracking off."
  type        = map(string)
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for name, id in var.montonio_shipping_store_ids :
      contains(keys(local.ec2_environments), name) &&
      can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", id))
    ])
    error_message = "Use an existing deployment name and its lowercase Montonio shipping store UUID."
  }
}

locals {
  montonio_endpoints = {
    sandbox = {
      MONTONIO_PAYMENTS_API_URL = "https://sandbox-stargate.montonio.com/api"
      MONTONIO_SHIPPING_API_URL = "https://sandbox-shipping.montonio.com"
    }
    production = {
      MONTONIO_PAYMENTS_API_URL = "https://stargate.montonio.com/api"
      MONTONIO_SHIPPING_API_URL = "https://shipping.montonio.com"
    }
  }

  storefront_deployments = {
    for environment, config in local.storefront_config : environment => {
      config           = merge(config, local.montonio_endpoints[config.MONTONIO_MODE])
      shipment_enabled = local.ec2_environments[environment].enable_shipment_operator
      invoices_enabled = local.ec2_environments[environment].enable_invoices
      accounts_enabled = local.ec2_environments[environment].enable_customer_accounts
    }
  }

  deployment_environment_config = {
    for environment, app in local.storefront_deployments : "aws-${environment}" => merge(
      app.config,
      app.shipment_enabled ? {
        NUXT_PUBLIC_SALEOR_API_URL   = app.config.SALEOR_DASHBOARD_API_URL
        SALEOR_OPERATOR_API_URL      = app.config.SALEOR_API_URL
        SHIPMENT_OPERATOR_PUBLIC_URL = app.config.NUXT_PUBLIC_SITE_URL
      } : {},
      app.shipment_enabled && contains(keys(var.montonio_shipping_store_ids), environment) ? {
        MONTONIO_SHIPPING_STORE_ID = var.montonio_shipping_store_ids[environment]
      } : {},
      app.invoices_enabled ? {
        INVOICE_S3_BUCKET = local.invoice_bucket_names[environment]
      } : {},
    )
  }

  kamal_app_settings = {
    for environment, app in local.storefront_deployments : environment => merge({
      shipment_enabled = app.shipment_enabled
      extra_env_keys   = app.invoices_enabled ? ["INVOICE_S3_BUCKET"] : []
    }, app.accounts_enabled ? { account_redis_url = "redis://cache:6379/3" } : {})
  }
}
