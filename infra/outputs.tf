output "repository_url" {
  description = "URL of the application ECR repository."
  value       = aws_ecr_repository.application.repository_url
}

output "database_host" {
  description = "Private endpoint for the MySQL database."
  value       = aws_db_instance.enquiries.address
}

output "database_password" {
  description = "Generated MySQL password."
  value       = random_password.database.result
  sensitive   = true
}

output "cluster_name" {
  description = "Name of the EKS cluster."
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "EKS cluster API endpoint."
  value       = module.eks.cluster_endpoint
}

output "cluster_certificate_authority_data" {
  description = "Certificate authority data for the EKS cluster."
  value       = module.eks.cluster_certificate_authority_data
  sensitive   = true
}
