mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
}
mock_provider "github" {}
mock_provider "cloudflare" {}
mock_provider "random" {}

override_data {
  target = data.aws_ecr_lifecycle_policy_document.terrahorse
  values = { json = "{\"rules\":[]}" }
}

variables {
  cloudflare_api_token  = "fixture"
  cloudflare_account_id = "00000000000000000000000000000000"
}

run "preserve_tagged_releases" {
  command = plan
  plan_options {
    target = [aws_ecr_lifecycle_policy.terrahorse]
  }

  assert {
    condition = (
      aws_ecr_repository.terrahorse.image_tag_mutability == "IMMUTABLE" &&
      aws_ecr_lifecycle_policy.terrahorse.policy == data.aws_ecr_lifecycle_policy_document.terrahorse.json &&
      one(one(data.aws_ecr_lifecycle_policy_document.terrahorse.rule).selection).tag_status == "untagged"
    )
    error_message = "Do not expire immutable release tags. An active or rollback release may predate every newer build."
  }
}

run "refresh_dev_on_launch_template_change" {
  command = plan
  plan_options {
    target = [aws_autoscaling_group.ec2["dev"]]
  }

  override_resource {
    target          = aws_launch_template.ec2["dev"]
    override_during = plan
    values = {
      id             = "lt-0123456789abcdef0"
      latest_version = 42
    }
  }

  assert {
    condition = (
      aws_autoscaling_group.ec2["dev"].launch_template[0].version == "42" &&
      aws_autoscaling_group.ec2["dev"].instance_refresh[0].strategy == "Rolling" &&
      aws_autoscaling_group.ec2["dev"].instance_refresh[0].preferences[0].min_healthy_percentage == 0
    )
    error_message = "Dev must follow the numbered launch template version and allow the single host to stop before replacement."
  }
}
