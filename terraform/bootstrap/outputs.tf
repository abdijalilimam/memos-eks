output "terraform_role_arn" {
  description = "Role the Terraform pipeline signs in with"
  value       = aws_iam_role.terraform.arn
}

output "app_role_arn" {
  description = "Role the app pipeline signs in with"
  value       = aws_iam_role.app.arn
}