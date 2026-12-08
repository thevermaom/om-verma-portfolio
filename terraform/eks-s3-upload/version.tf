# Terraform settings for the PDF-uploader AWS side, for BOTH environments (dev + prod):
#   S3 bucket + IRSA role per environment, one ECR repository.
# Used by the pdfUploader part of the student-app chart (kubernates/helm/student-app, dev.yaml / prod.yaml).
#
# A SEPARATE Terraform folder (= its own state file) on purpose: the parent folder ../ needs my_ip and
# re-runs the EC2 website on apply. This one only touches IAM, S3 and ECR, so it can be applied/destroyed alone.
terraform {
  required_version = ">= 1.10" # use_lockfile below needs 1.10+

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Same state bucket as ../version.tf, DIFFERENT key (file) → the two folders never touch each other's state
  backend "s3" {
    bucket       = "omverma-tfstate"
    key          = "resume/eks-s3-upload.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags { # added to EVERY resource below (easy to find on the bill)
    tags = {
      project    = "om-eks-learning"
      app        = "pdf-uploader"
      managed-by = "terraform/eks-s3-upload"
    }
  }
}
