provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Environment = "dev"
      Project     = "eks-platform"
      ManagedBy   = "terraform"
      Repository  = "Saikiran6650/terraform-aws-eks-platform"
    }
  }
}

data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = var.state_bucket
    key    = "network-foundation/dev/terraform.tfstate"
    region = var.region
  }
}

module "platform" {
  source = "../../modules/eks-platform"

  name        = var.name
  environment = "dev"

  kubernetes_version = var.kubernetes_version

  private_subnet_ids = data.terraform_remote_state.network.outputs.private_subnet_ids
  vpc_cidr_block     = data.terraform_remote_state.network.outputs.vpc_cidr_block

  # Public API endpoint in dev, restricted to named CIDRs. Without it every kubectl
  # command needs VPN access, which is friction this environment does not need to carry.
  endpoint_public_access = true
  public_access_cidrs    = var.api_allowed_cidrs

  node_groups = {
    # One group in dev. A separate tainted system group is the right pattern in production
    # but doubles the idle cost, and dev has little enough running that contention between
    # platform controllers and workloads is not a real risk.
    default = {
      instance_types = ["t3.large"]
      capacity_type  = "SPOT" # interruptions are acceptable here and cut the bill by ~70%
      min_size       = 2
      max_size       = 4
      desired_size   = 2
      disk_size      = 50
    }
  }

  access_entries = var.access_entries
  route53_zone_ids = var.route53_zone_ids

  tags = {
    CostCentre = "engineering"
  }
}
