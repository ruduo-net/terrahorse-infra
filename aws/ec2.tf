data "aws_ami" "amazon-linux-2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023*-arm64"]
  }

  filter {
    name   = "state"
    values = ["available"]
  }
}

resource "aws_security_group" "ec2" {
  name        = "${local.account_name}-ec2"
  description = "TerraHorse EC2 host with outbound HTTPS only"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${local.account_name}-ec2"
  }
}

resource "aws_vpc_security_group_egress_rule" "ec2-https" {
  security_group_id = aws_security_group.ec2.id
  description       = "HTTPS egress"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "ec2-smtp-tls" {
  security_group_id = aws_security_group.ec2.id
  description       = "SMTP implicit TLS egress"
  ip_protocol       = "tcp"
  from_port         = 465
  to_port           = 465
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "ec2-cloudflare-http2" {
  security_group_id = aws_security_group.ec2.id
  description       = "Cloudflare Tunnel HTTP/2 egress"
  ip_protocol       = "tcp"
  from_port         = 7844
  to_port           = 7844
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "ec2-cloudflare-quic" {
  security_group_id = aws_security_group.ec2.id
  description       = "Cloudflare Tunnel QUIC egress"
  ip_protocol       = "udp"
  from_port         = 7844
  to_port           = 7844
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_ebs_volume" "data" {
  for_each          = local.ec2_environments
  availability_zone = each.value.availability_zone
  encrypted         = true
  size              = each.value.data_volume_size_gib
  type              = each.value.data_volume_type

  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Name        = "${each.value.name}-data"
    Environment = each.key
  }
}

locals {
  storefront_compose_service = {
    kamal   = "terrahorse-backend.service"
    compose = "terrahorse.service"
  }

  kamal_storefront_settings = {
    for environment, config in local.ec2_environments : environment => {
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
      endpoints = {
        for name in [
          "NUXT_PUBLIC_SITE_URL",
          "PAYMENT_CALLBACK_ORIGIN",
          "SALEOR_API_URL",
          "MONTONIO_PAYMENTS_API_URL",
          "MONTONIO_SHIPPING_API_URL",
        ] : name => local.github_environment_variables["aws-${environment}"][name]
      }
      extra_env_keys = [
        for name in ["NUXT_PUBLIC_PRODUCT_EDITOR_URL", "INVOICE_S3_BUCKET"] : name
        if contains(keys(local.github_environment_variables["aws-${environment}"]), name)
      ]
    } if config.storefront_deployer == "kamal"
  }

  ec2_reconcilers = {
    for environment, config in local.ec2_environments : environment => templatefile("${path.module}/cloud_init/${config.reconciler_template}", {
      environment           = environment
      dashboard_admin_email = config.dashboard_admin_email
      runtime_environment   = config.storefront_runtime_environment
      storefront_deployer   = config.storefront_deployer
      compose_service       = local.storefront_compose_service[config.storefront_deployer]
    })
  }

  ec2_cloud_init = {
    for environment, config in local.ec2_environments : environment => "#cloud-config\n${yamlencode({
      write_files = concat([
        {
          path        = "/etc/terrahorse/aws.env"
          owner       = "root:root"
          permissions = "0644"
          content     = "AWS_REGION=${data.aws_region.current.region}\n"
        },
        {
          path        = "/usr/local/sbin/terrahorse-bootstrap"
          owner       = "root:root"
          permissions = "0755"
          content = templatefile("${path.module}/cloud_init/bootstrap.sh.tftpl", {
            data_volume_id         = aws_ebs_volume.data[environment].id
            initialize_data_volume = config.initialize_data_volume
            compose_service        = local.storefront_compose_service[config.storefront_deployer]
          })
        },
        {
          path        = "/usr/local/sbin/terrahorse-reconcile"
          owner       = "root:root"
          permissions = "0755"
          content     = local.ec2_reconcilers[environment]
        },
        {
          path        = "/etc/systemd/system/${local.storefront_compose_service[config.storefront_deployer]}"
          owner       = "root:root"
          permissions = "0644"
          content = templatefile(
            "${path.module}/cloud_init/${local.storefront_compose_service[config.storefront_deployer]}.tftpl",
            { compose_file = config.compose_file }
          )
        },
        {
          path        = "/etc/systemd/system/terrahorse-reconciler.service"
          owner       = "root:root"
          permissions = "0644"
          content     = file("${path.module}/cloud_init/terrahorse-reconciler.service")
        }
        ], config.storefront_deployer == "kamal" ? concat([
          for entry in [
            {
              path   = "/etc/terrahorse/compose.backend.yml"
              source = "cloud_init/compose.backend.yml"
            },
            {
              path   = "/etc/terrahorse/kamal/storefront.yml"
              source = "../kamal/storefront.yml"
            },
            {
              path   = "/etc/terrahorse/kamal/local.rb"
              source = "../kamal/local.rb"
            },
            {
              path        = "/var/lib/terrahorse-kamal/.kamal/secrets"
              source      = "../.kamal/secrets"
              permissions = "0600"
            },
            {
              path        = "/usr/local/sbin/terrahorse-deploy-storefront"
              source      = "../scripts/deploy-storefront.sh"
              permissions = "0755"
            },
            {
              path        = "/usr/local/sbin/terrahorse-render-storefront-env"
              source      = "../scripts/render-storefront-env.sh"
              permissions = "0755"
            },
            ] : {
            path        = entry.path
            owner       = "root:root"
            permissions = try(entry.permissions, "0644")
            content     = file("${path.module}/${entry.source}")
          }
          ], [
          {
            path        = "/etc/terrahorse/kamal/storefront.json"
            owner       = "root:root"
            permissions = "0644"
            content     = jsonencode(local.kamal_storefront_settings[environment])
          }
        ]) : local.storefront_log_files[environment], config.enable_shipment_operator ? [
        {
          path        = "/usr/local/sbin/terrahorse-reconcile-shipment-dev"
          owner       = "root:root"
          permissions = "0755"
          content     = file("${path.module}/../scripts/reconcile-shipment-dev.sh")
        },
        {
          path        = "/etc/systemd/system/terrahorse-shipment-operator.service"
          owner       = "root:root"
          permissions = "0644"
          content     = file("${path.module}/cloud_init/terrahorse-shipment-operator.service")
        },
        {
          path        = "/etc/systemd/system/terrahorse-shipment-operator.timer"
          owner       = "root:root"
          permissions = "0644"
          content     = file("${path.module}/cloud_init/terrahorse-shipment-operator.timer")
        }
      ] : [])
      runcmd = concat(config.mask_sshd ? [
        ["systemctl", "mask", "--now", "sshd.service"],
        ] : [], [
        ["/usr/local/sbin/terrahorse-bootstrap"]
      ], config.enable_shipment_operator ? [["systemctl", "enable", "--now", "terrahorse-shipment-operator.timer"]] : [])
      swap = {
        filename = "/swapfile"
        size     = 1073741824
      }
    })}"
  }
}

resource "aws_launch_template" "ec2" {
  for_each      = local.ec2_environments
  name_prefix   = "${each.value.name}-"
  image_id      = data.aws_ami.amazon-linux-2023.id
  instance_type = each.value.instance_type

  iam_instance_profile {
    name = aws_iam_instance_profile.ec2[each.key].name
  }

  dynamic "metadata_options" {
    for_each = each.value.require_imdsv2 ? [true] : []

    content {
      http_endpoint               = "enabled"
      http_tokens                 = "required"
      http_put_response_hop_limit = 1
    }
  }

  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      encrypted             = true
      volume_type           = "gp3"
      volume_size           = each.value.root_volume_size_gib
      delete_on_termination = true
    }
  }

  network_interfaces {
    associate_public_ip_address = true
    security_groups             = [aws_security_group.ec2.id]
  }

  # EC2 caps decoded user data at 16 KiB; cloud-init transparently expands gzip payloads.
  user_data = base64gzip(local.ec2_cloud_init[each.key])

  tag_specifications {
    resource_type = "instance"

    tags = merge(
      {
        Name        = each.value.name
        Environment = each.key
      },
      length([
        aws_iam_role_policy_attachment.ec2-ssm[each.key].id,
        aws_iam_role_policy_attachment.ec2-ecr-read-only[each.key].id,
        aws_iam_role_policy.storefront-logs[each.key].id,
      ]) > 0 ? {} : {}
    )
  }
}

resource "aws_autoscaling_group" "ec2" {
  for_each            = local.ec2_environments
  name                = each.value.name
  min_size            = each.value.min_size
  desired_capacity    = each.value.desired_capacity
  max_size            = each.value.max_size
  vpc_zone_identifier = [aws_subnet.dmz[each.value.availability_zone].id]

  health_check_type         = "EC2"
  health_check_grace_period = 900

  launch_template {
    id = aws_launch_template.ec2[each.key].id
    # With refresh disabled, future instances still use the latest launch template.
    version = each.value.refresh_on_launch_template_change ? tostring(aws_launch_template.ec2[each.key].latest_version) : "$Latest"
  }

  dynamic "instance_refresh" {
    for_each = each.value.refresh_on_launch_template_change ? [true] : []
    content {
      strategy = "Rolling"

      preferences {
        instance_warmup        = 900
        min_healthy_percentage = 0
      }
    }
  }

  tag {
    key                 = "Name"
    value               = each.value.name
    propagate_at_launch = true
  }

  tag {
    key                 = "Environment"
    value               = each.key
    propagate_at_launch = true
  }
}
