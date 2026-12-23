variable "project_name" {
  type    = string
  default = "leo-transport"
}

variable "aws_region" {
  type    = string
  default = "eu-west-2"
}

variable "kubernetes_version" {
  type    = string
  default = "1.36"
}

variable "vpc_cidr" {
  type    = string
  default = "10.40.0.0/16"
}

variable "cluster_endpoint_public_access_cidrs" {
  type        = list(string)
  description = "IPv4 CIDR ranges allowed to reach the public EKS Kubernetes API endpoint."
  default     = ["0.0.0.0/0"]

  validation {
    condition     = length(var.cluster_endpoint_public_access_cidrs) > 0 && alltrue([for cidr in var.cluster_endpoint_public_access_cidrs : can(cidrnetmask(cidr))])
    error_message = "Provide at least one valid IPv4 CIDR range for the public EKS API endpoint."
  }
}

variable "github_actions_role_arn" {
  type        = string
  description = "IAM role assumed by the GitHub Actions deployment workflow."
  default     = "arn:aws:iam::258063471393:role/github-action"
}
