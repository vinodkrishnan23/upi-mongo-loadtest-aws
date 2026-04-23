output "public_ip" {
  value       = aws_instance.k6_runner.public_ip
  description = "Public IPv4 of the k6 runner (if associate_public_ip_address=true)."
}

output "private_ip" {
  value       = aws_instance.k6_runner.private_ip
  description = "Private IPv4 of the k6 runner."
}

output "ssh_hint" {
  value       = aws_instance.k6_runner.public_ip != "" ? "ssh -i your-key.pem ec2-user@${aws_instance.k6_runner.public_ip}" : "k6 runner has no public IP; use a bastion or SSM"
  description = "How to SSH to the runner."
}

output "runner_paths" {
  value = join("\n", [
    "/home/ec2-user/demo/seed.mjs",
    "/home/ec2-user/demo/payment-scenarios.js",
    "/home/ec2-user/demo/SEED_AND_RUN.txt",
    "/var/log/k6-runner-bootstrap.log",
  ])
  description = "Where scripts and logs land on the runner."
}

output "allowed_ssh_cidr_effective" {
  value       = local.allowed_ssh_cidr_effective
  description = "CIDR blocks allowed to SSH (port 22) after applying allowed_ssh_cidr_auto / allowed_ssh_cidr."
}

