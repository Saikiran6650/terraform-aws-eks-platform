variable "region" {
  description = "AWS region. Must match the region the network foundation was deployed into."
  type        = string
  default     = "us-east-1"
}

variable "name" {
  description = "Platform name, combined with the environment to name the cluster."
  type        = string
  default     = "platform"
}

variable "state_bucket" {
  description = "S3 bucket holding Terraform state, used to read the network foundation's outputs."
  type        = string
  default     = "tfstate-CHANGEME-123456789012"
}

variable "kubernetes_version" {
  description = "Kubernetes minor version. Upgrade dev first, then promote the same value to prod."
  type        = string
  default     = "1.31"
}

variable "api_allowed_cidrs" {
  description = "CIDRs permitted to reach the public Kubernetes API endpoint. Production refuses 0.0.0.0/0."
  type        = list(string)
  default     = []
}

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

variable "route53_zone_ids" {
  description = "Hosted zones ExternalDNS and cert-manager may write to. Empty disables both IRSA roles."
  type        = list(string)
  default     = []
}
