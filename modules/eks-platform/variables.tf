variable "name" {
  description = "Platform name. Combined with the environment to name the cluster."
  type        = string
  default     = "platform"
}

variable "environment" {
  description = "Environment name. \"prod\" arms the production interlocks in the eks module."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of dev, staging, prod."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes minor version. Pin it and upgrade deliberately; EKS charges extended support fees once a version leaves standard support."
  type        = string
  default     = "1.31"
}

# --- network (from terraform-aws-network-foundation) -----------------------

variable "private_subnet_ids" {
  description = "Private subnets for the control plane ENIs and the nodes. Two or more availability zones."
  type        = list(string)
}

variable "vpc_cidr_block" {
  description = "VPC CIDR, used to scope the node DNS egress rule to the VPC resolver rather than the internet."
  type        = string
}

variable "endpoint_public_access" {
  description = "Expose the Kubernetes API to the internet. Off means kubectl and CI need VPN or bastion access."
  type        = bool
  default     = true
}

variable "public_access_cidrs" {
  description = "CIDRs permitted to reach the public API endpoint. Production refuses 0.0.0.0/0."
  type        = list(string)
  default     = []
}

# --- compute ---------------------------------------------------------------

variable "node_groups" {
  description = <<-EOT
    Managed node groups, keyed by name. See the eks module for the full object shape.

    A `system` group tainted CriticalAddonsOnly is the usual pattern: platform controllers
    land there, application workloads do not, and a runaway application cannot starve the
    CNI or CoreDNS of capacity.
  EOT

  type = map(object({
    instance_types             = optional(list(string), ["t3.large"])
    capacity_type              = optional(string, "ON_DEMAND")
    min_size                   = optional(number, 2)
    max_size                   = optional(number, 4)
    desired_size               = optional(number, 2)
    disk_size                  = optional(number, 50)
    max_unavailable_percentage = optional(number, 33)
    subnet_ids                 = optional(list(string))
    labels                     = optional(map(string), {})
    taints = optional(list(object({
      key    = string
      value  = optional(string)
      effect = string
    })), [])
  }))
}

# --- access ----------------------------------------------------------------

variable "access_entries" {
  description = "IAM principals granted cluster access, replacing the aws-auth ConfigMap."

  type = map(object({
    principal_arn     = string
    kubernetes_groups = optional(list(string), [])
    policy_associations = optional(list(object({
      policy_arn        = string
      access_scope_type = optional(string, "cluster")
      namespaces        = optional(list(string), [])
    })), [])
  }))

  default = {}
}

# --- DNS and certificates --------------------------------------------------

variable "route53_zone_ids" {
  description = <<-EOT
    Hosted zones ExternalDNS and cert-manager may write to.

    Empty disables both IRSA roles. Scope this as narrowly as possible: unscoped Route53
    write access means a compromised controller can repoint every record in the account,
    which is a complete traffic hijack rather than merely an outage.
  EOT
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Tags applied to every resource."
  type        = map(string)
  default     = {}
}
