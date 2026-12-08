# One PRIVATE S3 bucket PER environment (for_each over var.environments → dev, prod):
#   omverma-pdf-uploads-dev-430013478045   ← only role om-eks-pdf-uploader-dev  may use it
#   omverma-pdf-uploads-prod-430013478045  ← only role om-eks-pdf-uploader-prod may use it
# Each bucket:
#   private        → all public access blocked, no ACLs (BucketOwnerEnforced)
#   encrypted      → SSE-S3 (AES-256) on every object by default
#   HTTPS only     → bucket policy denies any request without TLS
#   self-cleaning  → objects under uploads/ expire after var.expire_after_days
# In state they are called aws_s3_bucket.uploads["dev"] and aws_s3_bucket.uploads["prod"].

data "aws_caller_identity" "current" {} # my account id (430013478045)

resource "aws_s3_bucket" "uploads" {
  for_each      = var.environments
  bucket        = "${var.bucket_prefix}-${each.key}-${data.aws_caller_identity.current.account_id}"
  force_destroy = true # demo buckets: "terraform destroy" may delete them even with PDFs inside
  tags          = { environment = each.key }
}

resource "aws_s3_bucket_public_access_block" "uploads" {
  for_each                = aws_s3_bucket.uploads # one per bucket above (same keys: dev, prod)
  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "uploads" {
  for_each = aws_s3_bucket.uploads
  bucket   = each.value.id
  rule {
    object_ownership = "BucketOwnerEnforced" # ACLs off: only IAM/bucket policies decide access
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "uploads" {
  for_each = aws_s3_bucket.uploads
  bucket   = each.value.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "uploads" {
  for_each = aws_s3_bucket.uploads
  bucket   = each.value.id
  rule {
    id     = "expire-demo-uploads"
    status = "Enabled"
    filter {
      prefix = var.upload_prefix
    }
    expiration {
      days = var.expire_after_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

# Deny every request that does not use HTTPS (boto3 always uses HTTPS, so the app is fine)
data "aws_iam_policy_document" "bucket_tls_only" {
  for_each = aws_s3_bucket.uploads
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [each.value.arn, "${each.value.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "uploads" {
  for_each   = aws_s3_bucket.uploads
  bucket     = each.value.id
  policy     = data.aws_iam_policy_document.bucket_tls_only[each.key].json
  depends_on = [aws_s3_bucket_public_access_block.uploads] # avoid a race on first create
}
