# INPUTS. Used in other files as var.<name>, e.g. var.region.
# A "default" is used unless you override it:  terraform apply -var="my_ip=1.2.3.4"
# No default (my_ip) → Terraform asks for it when you run plan/apply.

# AWS region for everything (version.tf → provider "aws")
variable "region" {
  default = "ap-south-1" # Mumbai
}

# Name of the single practice bucket (main.tf → aws_s3_bucket.demo)
variable "bucket_name" {
  default = "krishna1om2yash3som4" # must be globally unique and lowercase
}

# The address range for the whole VPC (65,536 addresses)
variable "vpc_cidr" {
  default = "10.0.0.0/16"
}

# A smaller range for the public subnet (256 addresses)
variable "public_subnet_cidr" {
  default = "10.0.1.0/24"
}

# A smaller range for the private subnet (256 addresses)
variable "private_subnet_cidr" {
  default = "10.0.2.0/24"
}

# Your home/office IP. No default, so Terraform will ask for it.
variable "my_ip" {
  description = "Your public IP address, e.g. 49.36.12.34"
  type        = string
}

# Where your public key file is (made with: ssh-keygen -t ed25519 -f ~/.ssh/tf-ec2-key)
# ec2.tf uploads it to AWS; the private half (~/.ssh/tf-ec2-key) stays on your laptop
variable "public_key_path" {
  default = "~/.ssh/tf-ec2-key.pub"
}

# One bucket will be created for EACH name in this list
variable "bucket_names" {
  type = list(string) # a list of text values
  default = [
    "krishna1om2yash3som4-iron-man",
    "krishna1om2yash3som4-krish",
    "krishna1om2yash3som4-spider-man",
  ]
}


