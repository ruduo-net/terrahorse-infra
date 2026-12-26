locals {
  kamal_storefront_settings = {
    for environment, config in local.ec2_environments : environment => merge(local.kamal_app_settings[environment], {
      region              = data.aws_region.current.region
      parameter_prefix    = "/${local.account_name}/${environment}/ec2"
      role_prefix         = "arn:aws:sts::${data.aws_caller_identity.current.account_id}:assumed-role/${aws_iam_role.ec2[environment].name}/"
      env_file            = "/run/terrahorse-storefront/web.env"
      registry            = split("/", aws_ecr_repository.terrahorse.repository_url)[0]
      repository          = aws_ecr_repository.terrahorse.name
      service             = "${local.account_name}-${environment}-storefront"
      tag_prefix          = "${environment}-storefront"
      log_group           = aws_cloudwatch_log_group.storefront[environment].name
      host                = local.cloudflare_tunnel_hostnames[environment]
      runtime_environment = config.storefront_runtime_environment
      recovery_seed       = config.recovery_seed
      endpoints = {
        for name in [
          "NUXT_PUBLIC_SITE_URL",
          "PAYMENT_CALLBACK_ORIGIN",
          "SALEOR_API_URL",
          "MONTONIO_MODE",
          "MONTONIO_PAYMENTS_API_URL",
          "MONTONIO_SHIPPING_API_URL",
        ] : name => local.ec2_runtime_config["aws-${environment}"][name]
      }
    })
  }

  kamal_host_sources = {
    "/etc/terrahorse/kamal/storefront.yml"        = { file = "kamal/storefront.yml" }
    "/etc/terrahorse/kamal/local.rb"              = { file = "kamal/local.rb" }
    "/etc/terrahorse/kamal/origins.conf"          = { file = "kamal/origins.conf" }
    "/etc/terrahorse/kamal/runtime-env.jq"        = { file = "kamal/runtime-env.jq" }
    "/var/lib/terrahorse-kamal/.kamal/secrets"    = { file = ".kamal/secrets", mode = "0600" }
    "/usr/local/lib/terrahorse/recovery.sh"       = { file = "scripts/recovery.sh" }
    "/usr/local/bin/kamal"                        = { file = "scripts/kamal.sh", mode = "0755" }
    "/usr/local/sbin/terrahorse-deploy"           = { file = "scripts/deploy.sh", mode = "0755" }
    "/usr/local/sbin/terrahorse-render-kamal-env" = { file = "scripts/render-kamal-env.sh", mode = "0755" }
  }

  kamal_host_files = {
    for environment, settings in local.kamal_storefront_settings : environment => concat([
      for target_path, source in local.kamal_host_sources : {
        path        = target_path
        owner       = "root:root"
        permissions = try(source.mode, "0644")
        content     = file("${path.module}/../${source.file}")
      }
      ], [
      {
        path        = "/etc/terrahorse/kamal/storefront.json"
        owner       = "root:root"
        permissions = "0644"
        content     = jsonencode(settings)
      },
      {
        path        = "/etc/systemd/system/docker.service.d/terrahorse-data.conf"
        owner       = "root:root"
        permissions = "0644"
        content     = "[Unit]\nRequiresMountsFor=/opt/terrahorse/data\n"
      }
    ])
  }
}
