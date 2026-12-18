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

variable "deployment_role_arn" {
  type        = string
  description = "Existing IAM user or role granted administrator access to the EKS cluster."

  validation {
    condition     = can(regex("^arn:[^:]+:iam::[0-9]{12}:(role|user)/[^[:space:]]+$", var.deployment_role_arn))
    error_message = "deployment_role_arn must be an IAM role or user ARN."
  }
}

variable "cluster_endpoint_public_access_cidrs" {
  type        = list(string)
  description = "IPv4 CIDR ranges allowed to reach the public EKS Kubernetes API endpoint. Set these to the Terraform runner or administrator egress IP ranges."

  validation {
    condition     = length(var.cluster_endpoint_public_access_cidrs) > 0 && alltrue([for cidr in var.cluster_endpoint_public_access_cidrs : can(cidrnetmask(cidr))])
    error_message = "Provide at least one valid IPv4 CIDR range for the public EKS API endpoint."
  }
}
