# One IAM ROLE PER environment – IRSA (IAM Roles for Service Accounts).
#
#   pod in namespace dev, ServiceAccount student-app-pdf-uploader
#     │ 1. EKS mounts a signed token: "I am system:serviceaccount:dev:student-app-pdf-uploader, issued by om-eks"
#     ▼
#   STS AssumeRoleWithWebIdentity
#     │ 2. AWS checks the token against role om-eks-pdf-uploader-dev's trust policy (issuer + sub + aud)
#     ▼
#   temporary keys  →  3. only put/get/list in uploads/ of bucket omverma-pdf-uploads-DEV-…
#
# Same for prod with namespace prod → role om-eks-pdf-uploader-prod → the prod bucket.
# A dev pod's token says "...:dev:..." → the prod role's trust policy rejects it. dev can never touch prod's PDFs.
#
# The OIDC provider itself already exists: eksctl made it (kubernates/eks/cluster.yaml → iam.withOIDC: true).
# Terraform only LOOKS IT UP ("data"), so destroying this folder never breaks the cluster's other IRSA roles.

data "aws_eks_cluster" "this" {
  name = var.cluster_name
}

data "aws_iam_openid_connect_provider" "eks" {
  url = data.aws_eks_cluster.this.identity[0].oidc[0].issuer # https://oidc.eks.ap-south-1.amazonaws.com/id/…
}

locals {
  oidc_host = replace(data.aws_iam_openid_connect_provider.eks.url, "https://", "") # oidc.eks.ap-south-1…/id/…
}

# ---------- WHO may become the role (trust policy), one per environment ----------
data "aws_iam_policy_document" "trust" {
  for_each = var.environments
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.eks.arn] # tokens from om-eks only
    }

    # ONLY this ServiceAccount in THIS environment's namespace – no other pod/namespace can use the role
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = ["system:serviceaccount:${each.key}:${var.service_account}"]
    }

    # the token must be meant for AWS STS
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "pdf_uploader" {
  for_each             = var.environments
  name                 = "${var.cluster_name}-pdf-uploader-${each.key}" # om-eks-pdf-uploader-dev / -prod
  description          = "IRSA role for ${each.key}/${var.service_account}: upload PDFs to ${aws_s3_bucket.uploads[each.key].bucket}"
  assume_role_policy   = data.aws_iam_policy_document.trust[each.key].json
  max_session_duration = 3600
  tags                 = { environment = each.key }
}

# ---------- WHAT the role may do (least privilege): only ITS environment's bucket ----------
data "aws_iam_policy_document" "s3_access" {
  for_each = var.environments

  # see what is in the uploads/ folder (the app's file list)
  statement {
    sid       = "ListUploadsFolder"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.uploads[each.key].arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${var.upload_prefix}*"]
    }
  }

  # write, read and delete PDFs – only inside uploads/ (the Delete button in the app; no versioning → permanent)
  statement {
    sid       = "ReadWriteDeleteUploads"
    effect    = "Allow"
    actions   = ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.uploads[each.key].arn}/${var.upload_prefix}*"]
  }
}

resource "aws_iam_role_policy" "s3_access" {
  for_each = var.environments
  name     = "s3-pdf-uploads-${each.key}"
  role     = aws_iam_role.pdf_uploader[each.key].id
  policy   = data.aws_iam_policy_document.s3_access[each.key].json
}
