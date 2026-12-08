locals {
  dev_storefront_reconciler = templatefile("${path.module}/cloud_init/terrahorse-reconcile-product-editor.sh.tftpl", {
    environment           = "dev"
    dashboard_admin_email = local.ec2_environments.dev.dashboard_admin_email
  })

  dev_storefront_log_files = [
    {
      path        = "/etc/terrahorse/compose.storefront-logs.yml"
      owner       = "root:root"
      permissions = "0644"
      content = yamlencode({
        services = {
          storefront = {
            logging = {
              driver = "awslogs"
              options = {
                awslogs-group        = aws_cloudwatch_log_group.dev-storefront.name
                awslogs-region       = data.aws_region.current.region
                awslogs-create-group = "false"
                mode                 = "non-blocking"
                max-buffer-size      = "4m"
              }
            }
          }
        }
      })
    },
    {
      path        = "/etc/systemd/system/terrahorse.service.d/storefront-logs.conf"
      owner       = "root:root"
      permissions = "0644"
      content     = <<-UNIT
        [Service]
        ExecStart=
        ExecStart=/usr/bin/docker compose -f ${local.ec2_environments.dev.compose_file} -f /etc/terrahorse/compose.storefront-logs.yml up -d
      UNIT
    },
  ]
}

resource "aws_cloudwatch_log_group" "dev-storefront" {
  name              = "/${local.account_name}/dev/storefront"
  retention_in_days = 731
}

resource "aws_iam_role_policy" "dev-storefront-logs" {
  name = "${local.account_name}-dev-storefront-logs"
  role = aws_iam_role.ec2["dev"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = "${aws_cloudwatch_log_group.dev-storefront.arn}:log-stream:*"
    }]
  })
}

resource "aws_ssm_document" "dev-storefront-logs" {
  name            = "${local.account_name}-dev-storefront-logs"
  document_type   = "Command"
  document_format = "JSON"
  target_type     = "/AWS::EC2::Instance"

  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Install CloudWatch logging for the TerraHorse dev storefront"
    mainSteps = [{
      action       = "aws:runShellScript"
      name         = "installDevStorefrontLogging"
      precondition = { StringEquals = ["platformType", "Linux"] }
      inputs = {
        timeoutSeconds = "90"
        runCommand = [templatefile("${path.module}/cloud_init/install-dev-storefront-logs.sh.tftpl", {
          dev_host_role = aws_iam_role.ec2["dev"].name
          files = concat(local.dev_storefront_log_files, [{
            path        = "/usr/local/sbin/terrahorse-reconcile"
            permissions = "0755"
            content     = local.dev_storefront_reconciler
          }])
        })]
      }
    }]
  })
}

resource "aws_ssm_association" "dev-storefront-logs" {
  association_name = "${local.account_name}-dev-storefront-logs"
  name             = aws_ssm_document.dev-storefront-logs.name
  document_version = aws_ssm_document.dev-storefront-logs.latest_version

  targets {
    key    = "tag:Name"
    values = [local.ec2_environments.dev.name]
  }

  depends_on = [aws_iam_role_policy.dev-storefront-logs]
}
