# OUTPUTS = values Terraform prints at the end of "terraform apply" (or any time with "terraform output").
# "for name, s in aws_instance.web" loops over the servers (only "a" now) → a map like { a = "http://1.2.3.4" }

# Website address of each server
output "website_urls" {
  value = { for name, s in aws_instance.web : name => "http://${s.public_ip}" }
}

# SSH command for each server (copy-paste to log in)
output "ssh_commands" {
  value = { for name, s in aws_instance.web : name => "ssh -i ~/.ssh/tf-ec2-key ubuntu@${s.public_ip}" }
}
