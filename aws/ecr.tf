resource "aws_ecr_repository" "terrahorse" {
  name                 = "terrahorse"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

data "aws_ecr_lifecycle_policy_document" "terrahorse" {
  rule {
    priority    = 1
    description = "Expire untagged images after 7 days"

    selection {
      tag_status   = "untagged"
      count_type   = "sinceImagePushed"
      count_unit   = "days"
      count_number = 7
    }

    action {
      type = "expire"
    }
  }

  rule {
    priority    = 2
    description = "Keep the newest 45 tagged images"

    selection {
      tag_status       = "tagged"
      tag_pattern_list = ["*"]
      count_type       = "imageCountMoreThan"
      count_number     = 45
    }

    action {
      type = "expire"
    }
  }
}

resource "aws_ecr_lifecycle_policy" "terrahorse" {
  repository = aws_ecr_repository.terrahorse.name
  policy     = data.aws_ecr_lifecycle_policy_document.terrahorse.json
}

resource "aws_ecr_repository" "terrahorse-release" {
  name                 = "terrahorse-release"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

data "aws_ecr_lifecycle_policy_document" "terrahorse-release" {
  rule {
    priority    = 1
    description = "Keep the newest 20 release bundles"

    selection {
      tag_status       = "tagged"
      tag_pattern_list = ["release-*"]
      count_type       = "imageCountMoreThan"
      count_number     = 20
    }

    action {
      type = "expire"
    }
  }
}

resource "aws_ecr_lifecycle_policy" "terrahorse-release" {
  repository = aws_ecr_repository.terrahorse-release.name
  policy     = data.aws_ecr_lifecycle_policy_document.terrahorse-release.json
}
