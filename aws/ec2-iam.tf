data "aws_iam_policy_document" "ec2-trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ec2" {
  for_each = local.ec2_environments

  name               = "${local.account_name}-ec2-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.ec2-trust.json
}

resource "aws_iam_role_policy_attachment" "ec2-ssm" {
  for_each = local.ec2_environments

  role       = aws_iam_role.ec2[each.key].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "ec2-ecr-read-only" {
  for_each = local.ec2_environments

  role       = aws_iam_role.ec2[each.key].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

data "aws_iam_policy_document" "ec2-volume" {
  statement {
    effect = "Allow"

    actions = [
      "ec2:AttachVolume",
      "ec2:DescribeVolumes",
    ]

    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "ec2-volume" {
  for_each = local.ec2_environments

  name   = "${local.account_name}-ec2-volume-${each.key}"
  role   = aws_iam_role.ec2[each.key].id
  policy = data.aws_iam_policy_document.ec2-volume.json
}

data "aws_iam_policy_document" "ec2-parameters" {
  for_each = local.ec2_environments

  statement {
    effect = "Allow"

    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
    ]

    resources = [
      "arn:aws:ssm:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:parameter/terrahorse/${each.key}/*",
    ]
  }

  statement {
    effect  = "Allow"
    actions = ["ssm:PutParameter"]

    resources = [
      "arn:aws:ssm:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:parameter/terrahorse/${each.key}/ec2/deploy/status",
    ]
  }

  dynamic "statement" {
    for_each = length(local.database_owned_runtime_parameter_arns[each.key]) == 0 ? [] : [local.database_owned_runtime_parameter_arns[each.key]]

    content {
      sid       = "PublishDatabaseOwnedRuntimeParameters"
      effect    = "Allow"
      actions   = ["ssm:PutParameter"]
      resources = statement.value
    }
  }

  statement {
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "ec2-parameters" {
  for_each = local.ec2_environments

  name   = "${local.account_name}-ec2-parameters-${each.key}"
  role   = aws_iam_role.ec2[each.key].id
  policy = data.aws_iam_policy_document.ec2-parameters[each.key].json
}

resource "aws_iam_instance_profile" "ec2" {
  for_each = local.ec2_environments

  name = "${local.account_name}-ec2-${each.key}"
  role = aws_iam_role.ec2[each.key].name
}

resource "aws_iam_role_policy" "dev-storefront-loopback-ssh" {
  name = "terrahorse-dev-storefront-loopback-ssh"
  role = aws_iam_role.ec2["dev"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "ec2-instance-connect:SendSSHPublicKey"
      Resource = "arn:aws:ec2:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:instance/*"
      Condition = {
        StringEquals = {
          "ec2:osuser"           = "ec2-user"
          "aws:ResourceTag/Name" = local.ec2_environments["dev"].name
        }
      }
    }]
  })
}
