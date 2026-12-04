# Terraform settings: which providers (plugins) to download and where to keep the STATE file.
# State = Terraform's memory of what it created (IDs of the VPC, server …). Lose it and Terraform
# forgets it owns those things.
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws" # the official AWS plugin, downloaded by "terraform init"
      version = "~> 5.0"        # any 5.x version (not 6.0 – could have breaking changes)
    }
  }

  # Store the state file in S3 (bucket created by hand) instead of on my laptop
  # (so it is safe if the laptop dies, and can be shared; the bucket can't be made by this same Terraform)
  backend "s3" {
    bucket       = "omverma-tfstate"          # the bucket I created manually
    key          = "resume/terraform.tfstate" # folder/file name INSIDE the bucket
    region       = "ap-south-1"               # Mumbai
    encrypt      = true                       # store the file encrypted
    use_lockfile = true                       # lock: stops two applies running at once
  }
}

# Settings for the AWS plugin: which region to create things in.
# Login comes from the AWS CLI ("aws configure" / "aws login"), never written in this file.
provider "aws" {
  region = var.region
}
