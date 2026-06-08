output "cluster_name" {
  value = module.eks.cluster_name
}

output "region" {
  value = var.region
}

output "ecr_repository_url" {
  value = aws_ecr_repository.vigil.repository_url
}

output "alb_controller_role_arn" {
  description = "Annotate the aws-load-balancer-controller ServiceAccount with this."
  value       = module.alb_controller_irsa.iam_role_arn
}

output "configure_kubectl" {
  description = "Run this to point kubectl at the cluster."
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}

output "db_dsn" {
  description = "Postgres DSN for the vigil-db secret on EKS."
  value       = "postgresql://vigil:${random_password.db.result}@${aws_db_instance.vigil.address}:5432/vigil"
  sensitive   = true
}
