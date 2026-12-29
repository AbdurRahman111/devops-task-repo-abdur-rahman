output "app_url" {
  value = "http://${aws_instance.app.public_ip}"
}

output "EC2_INSTANCE_ID" {
  value = aws_instance.app.id
}

output "AWS_DEPLOY_ROLE_ARN" {
  value = aws_iam_role.deploy.arn
}

output "AWS_REGION" {
  value = var.region
}
