locals {
  compose_storefront_environments = {
    for environment, config in local.ec2_environments : environment => config
    if config.storefront_deployer == "compose"
  }

  storefront_log_files = {
    for environment, config in local.compose_storefront_environments : environment => [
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
                  awslogs-group        = aws_cloudwatch_log_group.storefront[environment].name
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
          ExecStart=/usr/bin/docker compose -f ${config.compose_file} -f /etc/terrahorse/compose.storefront-logs.yml up -d
        UNIT
      },
    ]
  }
}

resource "aws_cloudwatch_log_group" "storefront" {
  for_each = local.ec2_environments

  name              = "/${local.account_name}/${each.key}/storefront"
  retention_in_days = 731
}

data "aws_iam_policy_document" "storefront-logs" {
  for_each = local.ec2_environments

  statement {
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.storefront[each.key].arn}:log-stream:*"]
  }
}

resource "aws_iam_role_policy" "storefront-logs" {
  for_each = local.ec2_environments

  name   = "${local.account_name}-${each.key}-storefront-logs"
  role   = aws_iam_role.ec2[each.key].name
  policy = data.aws_iam_policy_document.storefront-logs[each.key].json
}

resource "aws_ssm_document" "storefront-logs" {
  for_each = local.compose_storefront_environments

  name            = "${local.account_name}-${each.key}-storefront-logs"
  document_type   = "Command"
  document_format = "JSON"
  target_type     = "/AWS::EC2::Instance"

  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Install CloudWatch logging for the TerraHorse ${each.key} storefront"
    mainSteps = [{
      action       = "aws:runShellScript"
      name         = "installStorefrontLogging"
      precondition = { StringEquals = ["platformType", "Linux"] }
      inputs = {
        timeoutSeconds = "90"
        runCommand = [templatefile("${path.module}/cloud_init/install-storefront-logs.sh.tftpl", {
          expected_host_role = aws_iam_role.ec2[each.key].name
          files = concat(local.storefront_log_files[each.key], [{
            path        = "/usr/local/sbin/terrahorse-reconcile"
            permissions = "0755"
            content     = local.ec2_reconcilers[each.key]
          }])
        })]
      }
    }]
  })
}

resource "aws_ssm_association" "storefront-logs" {
  for_each = local.compose_storefront_environments

  association_name = "${local.account_name}-${each.key}-storefront-logs"
  name             = aws_ssm_document.storefront-logs[each.key].name
  document_version = aws_ssm_document.storefront-logs[each.key].latest_version

  targets {
    key    = "tag:Name"
    values = [each.value.name]
  }

  depends_on = [aws_iam_role_policy.storefront-logs]
}
