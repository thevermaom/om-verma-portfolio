# ECR repository for the app's Docker image (kubernates/pdf-uploader/Dockerfile).
resource "aws_ecr_repository" "pdf_uploader" {
  name                 = "pdf-uploader"
  image_tag_mutability = "MUTABLE" # lets me push "1.0" again while learning
  force_delete         = true      # destroy works even with images inside

  image_scanning_configuration {
    scan_on_push = true # free basic vulnerability scan of every pushed image
  }
}

# keep only the newest 10 images (storage costs money)
resource "aws_ecr_lifecycle_policy" "pdf_uploader" {
  repository = aws_ecr_repository.pdf_uploader.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "keep last 10 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 10 }
      action       = { type = "expire" }
    }]
  })
}
