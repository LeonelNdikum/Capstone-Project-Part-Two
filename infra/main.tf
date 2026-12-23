terraform {
  required_version = ">= 1.10.0"
  backend "s3" {}
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 5.80" }
    helm   = { source = "hashicorp/helm", version = "~> 2.17" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
  }
}
provider "aws" {
  region = var.aws_region
  default_tags {
    tags = { Project = var.project_name, Environment = "prod", ManagedBy = "Terraform" }
  }
}

data "aws_eks_cluster" "this" {
  name       = module.eks.cluster_name
  depends_on = [module.eks]
}

data "aws_eks_cluster_auth" "this" {
  name       = module.eks.cluster_name
  depends_on = [module.eks]
}

provider "helm" {
  kubernetes {
    host                   = data.aws_eks_cluster.this.endpoint
    cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)
    token                  = data.aws_eks_cluster_auth.this.token
  }
}

data "aws_availability_zones" "available" { state = "available" }

locals {
  environment        = "prod"
  availability_zones = slice(data.aws_availability_zones.available.names, 0, 3)
  public_subnets     = [for i in range(3) : cidrsubnet(var.vpc_cidr, 8, i)]
  private_subnets    = [for i in range(3) : cidrsubnet(var.vpc_cidr, 8, i + 10)]
  cluster_name       = "eks-capstone-project"
}

module "vpc" {
  source                     = "terraform-aws-modules/vpc/aws"
  version                    = "5.21.0"
  name                       = "${var.project_name}-prod-vpc"
  cidr                       = var.vpc_cidr
  azs                        = local.availability_zones
  public_subnets             = local.public_subnets
  private_subnets            = local.private_subnets
  enable_nat_gateway         = true
  one_nat_gateway_per_az     = true
  enable_dns_hostnames       = true
  enable_dns_support         = true
  manage_default_network_acl = true
  public_subnet_tags = {
    "kubernetes.io/role/elb"                     = "1"
    "kubernetes.io/cluster/eks-capstone-project" = "shared"
  }
  private_subnet_tags = { "kubernetes.io/role/internal-elb" = "1", "karpenter.sh/discovery" = local.cluster_name }
}

resource "aws_ecr_repository" "application" {
  name                 = "ecr-capstone-project-2"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true
  image_scanning_configuration { scan_on_push = true }
  encryption_configuration { encryption_type = "AES256" }
}

resource "aws_ecr_lifecycle_policy" "application" {
  repository = aws_ecr_repository.application.name
  policy     = jsonencode({ rules = [{ rulePriority = 1, description = "Keep most recent 30 images", selection = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 30 }, action = { type = "expire" } }] })
}

resource "random_password" "database" {
  length  = 32
  special = false
}

resource "aws_db_subnet_group" "application" {
  name       = "${var.project_name}-prod"
  subnet_ids = module.vpc.private_subnets
}

resource "aws_security_group" "database" {
  name        = "${var.project_name}-prod-mysql"
  description = "MySQL access from application workloads in the VPC"
  vpc_id      = module.vpc.vpc_id
  ingress {
    from_port   = 3306
    to_port     = 3306
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_db_instance" "enquiries" {
  identifier              = "${var.project_name}-prod-mysql"
  engine                  = "mysql"
  instance_class          = "db.t3.micro"
  allocated_storage       = 20
  max_allocated_storage   = 100
  storage_type            = "gp3"
  storage_encrypted       = true
  db_name                 = "transport"
  username                = "transport"
  password                = random_password.database.result
  db_subnet_group_name    = aws_db_subnet_group.application.name
  vpc_security_group_ids  = [aws_security_group.database.id]
  publicly_accessible     = false
  backup_retention_period = 7
  skip_final_snapshot     = true
  deletion_protection     = false
}

module "eks" {
  source                                   = "terraform-aws-modules/eks/aws"
  version                                  = "20.37.1"
  cluster_name                             = local.cluster_name
  cluster_version                          = var.kubernetes_version
  enable_irsa                              = true
  bootstrap_self_managed_addons            = false
  cluster_endpoint_public_access           = true
  cluster_endpoint_public_access_cidrs     = var.cluster_endpoint_public_access_cidrs
  enable_cluster_creator_admin_permissions = true
  access_entries = {
    github_actions = {
      principal_arn = var.github_actions_role_arn
      policy_associations = {
        deploy = {
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminPolicy"
          access_scope = {
            type       = "namespace"
            namespaces = ["leo-transport-prod"]
          }
        }
      }
    }
  }
  cluster_addons = {
    coredns = {
      most_recent          = true
      configuration_values = jsonencode({ computeType = "Fargate" })
    }
  }
  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets
  fargate_profiles = {
    application = {
      name = "${var.project_name}-prod"
      selectors = [{
        namespace = "leo-transport-prod"
      }]
    }
    coredns = {
      name = "${var.project_name}-coredns"
      selectors = [{
        namespace = "kube-system"
        labels    = { "k8s-app" = "kube-dns" }
      }]
    }
    load_balancer_controller = {
      name = "${var.project_name}-aws-lbc"
      selectors = [{
        namespace = "kube-system"
        labels    = { "app.kubernetes.io/name" = "aws-load-balancer-controller" }
      }]
    }
  }
}

data "aws_iam_policy_document" "load_balancer_controller_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [module.eks.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${replace(module.eks.cluster_oidc_issuer_url, "https://", "")}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${replace(module.eks.cluster_oidc_issuer_url, "https://", "")}:sub"
      values   = ["system:serviceaccount:kube-system:aws-load-balancer-controller"]
    }
  }
}

resource "aws_iam_role" "load_balancer_controller" {
  name               = "${var.project_name}-prod-aws-load-balancer-controller"
  assume_role_policy = data.aws_iam_policy_document.load_balancer_controller_assume_role.json
}

resource "aws_iam_policy" "load_balancer_controller" {
  name        = "${var.project_name}-prod-aws-load-balancer-controller"
  description = "AWS Load Balancer Controller permissions for ${local.cluster_name}"
  policy      = file("${path.module}/aws-load-balancer-controller-iam-policy.json")
}

resource "aws_iam_role_policy_attachment" "load_balancer_controller" {
  role       = aws_iam_role.load_balancer_controller.name
  policy_arn = aws_iam_policy.load_balancer_controller.arn
}

resource "helm_release" "load_balancer_controller" {
  name       = "aws-load-balancer-controller"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  version    = "3.6.1"
  namespace  = "kube-system"
  timeout    = 600
  wait       = true
  atomic     = true

  set {
    name  = "clusterName"
    value = local.cluster_name
  }

  set {
    name  = "region"
    value = var.aws_region
  }

  set {
    name  = "vpcId"
    value = module.vpc.vpc_id
  }

  set {
    name  = "serviceAccount.create"
    value = "true"
  }

  set {
    name  = "serviceAccount.name"
    value = "aws-load-balancer-controller"
  }

  set {
    name  = "serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn"
    value = aws_iam_role.load_balancer_controller.arn
  }

  depends_on = [
    module.eks,
    aws_iam_role_policy_attachment.load_balancer_controller,
  ]
}
