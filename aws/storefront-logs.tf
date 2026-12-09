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
