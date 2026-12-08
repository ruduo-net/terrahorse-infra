locals {
  ec2_environments = {
    dev = {
      name                              = "${local.account_name}-dev-host"
      instance_type                     = "t4g.small"
      availability_zone                 = local.network.primary_az
      root_volume_size_gib              = 20
      data_volume_size_gib              = 2
      data_volume_type                  = "gp3"
      compose_file                      = "/opt/terrahorse/app/compose.ec2.yml"
      dashboard_admin_email             = "putinas.piliponis@ruduo.net"
      min_size                          = 1
      desired_capacity                  = 1
      max_size                          = 1
      storefront_deployer               = "kamal"
      storefront_runtime_environment    = "preview"
      reconciler_template               = "terrahorse-reconcile-product-editor.sh.tftpl"
      initialize_data_volume            = false
      enable_shipment_operator          = true
      mask_sshd                         = true
      require_imdsv2                    = true
      refresh_on_launch_template_change = false
      database_owned_runtime_parameters = toset([
        "SALEOR_CATALOG_APP_TOKEN",
        "SALEOR_COMMERCE_APP_TOKEN",
      ])
    }
    prod = {
      name                              = "${local.account_name}-prod-host"
      instance_type                     = "t4g.small"
      availability_zone                 = local.network.primary_az
      root_volume_size_gib              = 20
      data_volume_size_gib              = 2
      data_volume_type                  = "gp3"
      compose_file                      = "/opt/terrahorse/app/compose.ec2.yml"
      dashboard_admin_email             = "putinas.piliponis@ruduo.net"
      min_size                          = 0
      desired_capacity                  = 0
      max_size                          = 1
      storefront_deployer               = "compose"
      storefront_runtime_environment    = "production"
      reconciler_template               = "terrahorse-reconcile.sh.tftpl"
      initialize_data_volume            = true
      enable_shipment_operator          = false
      mask_sshd                         = false
      require_imdsv2                    = false
      refresh_on_launch_template_change = true
      database_owned_runtime_parameters = toset([])
    }
  }

  database_owned_runtime_parameter_arns = {
    for environment, config in local.ec2_environments : environment => [
      for name in config.database_owned_runtime_parameters :
      "arn:aws:ssm:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:parameter/terrahorse/${environment}/ec2/${name}"
    ]
  }
}
