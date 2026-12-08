# Printed after "terraform apply". Copy into kubernates/helm/student-app/dev.yaml and prod.yaml (pdfUploader:).

output "role_arns" {
  description = "→ dev.yaml / prod.yaml  pdfUploader.roleArn"
  value       = { for env, r in aws_iam_role.pdf_uploader : env => r.arn }
}

output "bucket_names" {
  description = "→ dev.yaml / prod.yaml  pdfUploader.s3.bucket"
  value       = { for env, b in aws_s3_bucket.uploads : env => b.bucket }
}

output "ecr_repository_url" {
  description = "→ values.yaml  pdfUploader.image.repository (one repo, both environments)"
  value       = aws_ecr_repository.pdf_uploader.repository_url
}

output "service_accounts" {
  description = "The only Kubernetes identity allowed to assume each role"
  value       = { for env in var.environments : env => "system:serviceaccount:${env}:${var.service_account}" }
}
