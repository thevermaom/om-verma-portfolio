# INPUTS. Defaults match the om-eks cluster and the student-app Helm chart (kubernates/helm/student-app).
# ⚠️ environments (= namespaces) + service_account MUST equal what the chart uses, or the pod cannot assume the role.

variable "region" {
  type    = string
  default = "ap-south-1"
}

variable "cluster_name" {
  description = "EKS cluster whose OIDC provider may assume the roles"
  type        = string
  default     = "om-eks"
}

# One bucket + one role PER environment in this list. Only dev for now (the task needs one environment).
# Add "prod" here to get om-eks-pdf-uploader-prod + its own bucket (then enable pdfUploader in prod.yaml);
# each role trusts only its own namespace, so dev pods could never read or write prod's PDFs.
variable "environments" {
  description = "Environments = Kubernetes namespaces (kubernates/helm/environments/00-namespaces.yaml)"
  type        = set(string)
  default     = ["dev"]
}

variable "service_account" {
  description = "ServiceAccount name the chart makes: <release>-pdf-uploader (release = student-app)"
  type        = string
  default     = "student-app-pdf-uploader"
}

variable "bucket_prefix" {
  description = "Bucket name = <prefix>-<env>-<account id> (bucket names are unique worldwide)"
  type        = string
  default     = "omverma-pdf-uploads"
}

variable "upload_prefix" {
  description = "The 'folder' in the bucket the app may write to (no leading /, trailing / required)"
  type        = string
  default     = "uploads/"
}

variable "expire_after_days" {
  description = "Uploaded PDFs are deleted automatically after this many days (demo data – keeps cost at ~0)"
  type        = number
  default     = 30
}
