provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Environment = "prod"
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
    key    = "network-foundation/prod/terraform.tfstate"
    region = var.region
  }
}

module "platform" {
  source = "../../modules/eks-platform"

  name = var.name

  # "prod" arms the interlocks: the API endpoint cannot be open to 0.0.0.0/0, a spot node
  # group needs at least three nodes, and control plane logs are retained for 90 days.
  environment = "prod"

  kubernetes_version = var.kubernetes_version

  private_subnet_ids = data.terraform_remote_state.network.outputs.private_subnet_ids
  vpc_cidr_block     = data.terraform_remote_state.network.outputs.vpc_cidr_block

  endpoint_public_access = true
  public_access_cidrs    = var.api_allowed_cidrs

  node_groups = {
    # Platform controllers only. The taint keeps application workloads off, so a runaway
    # deployment cannot starve the CNI, CoreDNS or the load balancer controller of capacity
    # — which is the failure that turns one bad deploy into a cluster-wide outage.
    system = {
      instance_types = ["t3.large"]
      capacity_type  = "ON_DEMAND"
      min_size       = 2
      max_size       = 4
      desired_size   = 2
      disk_size      = 50

      labels = { "node-role" = "system" }

      taints = [{
        key    = "CriticalAddonsOnly"
        value  = "true"
        effect = "NO_SCHEDULE"
      }]
    }

    # Application workloads. On-demand: spot interruptions give two minutes' notice, which
    # a request-serving tier can only absorb with explicit handling that does not exist yet.
    application = {
      instance_types = ["m6i.large", "m6a.large", "m5.large"] # diversified for capacity availability
      capacity_type  = "ON_DEMAND"
      min_size       = 3
      max_size       = 12
      desired_size   = 3
      disk_size      = 100

      labels = { "node-role" = "application" }
    }
  }

  access_entries   = var.access_entries
  route53_zone_ids = var.route53_zone_ids

  tags = {
    CostCentre = "engineering"
    DataClass  = "internal"
  }
}
