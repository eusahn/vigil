terraform {
  required_version = ">= 1.10"

  # Local state on purpose: this is a destroy-every-session demo cluster.
  # The risk to respect — losing this state file while a cluster is live means
  # an orphaned ~$0.10/hr cluster. `make eks-down` before deleting anything.
  required_providers {
    aws = {
      source = "hashicorp/aws"
      # 5.x: the terraform-aws-modules eks (~>20) / vpc (~>5) cap below 6.0.
      version = "~> 5.95"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "vigil"
      ManagedBy = "terraform"
    }
  }
}

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  name = "vigil"
  azs  = slice(data.aws_availability_zones.available.names, 0, 2)
}

# --- Network ----------------------------------------------------------------
# Public-subnet nodes, NO NAT Gateway (~$32/mo saved). Fine for a demo cluster
# that runs hours at a time; production would use private subnets + NAT or
# VPC endpoints. The ELB tag lets the AWS Load Balancer Controller discover
# these subnets for the ALB.

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"

  name = "${local.name}-vpc"
  cidr = "10.0.0.0/16"
  azs  = local.azs

  public_subnets          = ["10.0.0.0/20", "10.0.16.0/20"]
  enable_nat_gateway      = false
  map_public_ip_on_launch = true

  public_subnet_tags = {
    "kubernetes.io/role/elb"              = "1"
    "kubernetes.io/cluster/${local.name}" = "shared"
  }
}

# --- EKS --------------------------------------------------------------------

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.0"

  cluster_name    = local.name
  cluster_version = "1.31"

  cluster_endpoint_public_access = true
  enable_irsa                    = true # OIDC provider for ServiceAccount→IAM roles

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.public_subnets

  # Grant the applying principal cluster-admin so kubectl works post-apply.
  enable_cluster_creator_admin_permissions = true

  # No EBS CSI driver / StorageClass needed: nothing in-cluster claims a PVC.
  # State lives in RDS (see rds.tf); local dev uses an ephemeral emptyDir.
  cluster_addons = {
    coredns    = {}
    kube-proxy = {}
    vpc-cni    = {}
  }

  eks_managed_node_groups = {
    default = {
      instance_types = ["t3.small"]
      capacity_type  = "SPOT" # cheapest; fine for a demo
      min_size       = 1
      max_size       = 3
      desired_size   = 2
      subnet_ids     = module.vpc.public_subnets
    }
  }
}

# --- Image registry ---------------------------------------------------------

resource "aws_ecr_repository" "vigil" {
  name                 = "vigil"
  image_tag_mutability = "MUTABLE"
  force_delete         = true # demo: let `terraform destroy` clear images too

  image_scanning_configuration {
    scan_on_push = true
  }
}
