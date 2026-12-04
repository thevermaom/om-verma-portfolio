# S3 buckets (my first Terraform practice).
#
# Terraform reads ALL .tf files in this folder together – the file names are just for humans:
#   version.tf  → which plugins (providers) + where the state file is kept (S3)
#   variable.tf → inputs (region, CIDRs, my IP …)
#   main.tf     → S3 buckets (this file)
#   network.tf  → VPC, subnets, internet gateway, route tables (also used by the EKS cluster!)
#   ec2.tf      → firewall (security group), SSH key, Ubuntu server
#   website.tf  → copies the portfolio website onto the server and starts nginx
#   output.tf   → values printed after "terraform apply"
#
# Commands: terraform init (once) → terraform plan (preview) → terraform apply (do it) → terraform destroy (delete)

# resource "<type>" "<my name for it>" { settings }
resource "aws_s3_bucket" "demo" {
  bucket        = var.bucket_name # the bucket's real name in AWS (from variable.tf)
  force_destroy = true            # allows destroy even if the bucket has files
}


# ONE block → MANY buckets (one per name in var.bucket_names)
resource "aws_s3_bucket" "many" {
  for_each      = toset(var.bucket_names) # loop over every name in the list
  bucket        = each.value              # the current name in the loop
  force_destroy = true                    # allows destroy even if the bucket has files
}
# In state they are called aws_s3_bucket.many["krishna1om2yash3som4-iron-man"] etc.
