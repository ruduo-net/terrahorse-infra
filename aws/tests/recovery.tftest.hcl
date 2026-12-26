mock_provider "aws" {}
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
