output "cluster_name" {
  description = "Name of the cluster."
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "Kubernetes API endpoint."
  value       = module.eks.cluster_endpoint
}

output "cluster_version" {
  description = "Kubernetes minor version currently running."
  value       = module.eks.cluster_version
}

output "cluster_certificate_authority_data" {
  description = "Base64 CA certificate for the API server."
  value       = module.eks.cluster_certificate_authority_data
  sensitive   = true
}

output "cluster_security_group_id" {
  description = "Security group EKS attaches to the control plane ENIs and the nodes."
  value       = module.eks.cluster_security_group_id
}

output "oidc_provider_arn" {
  description = "IAM OIDC provider ARN. Needed to create further IRSA roles for application workloads."
  value       = module.eks.oidc_provider_arn
}

output "oidc_provider_host" {
  description = "OIDC issuer without the scheme, for building IRSA trust condition keys."
  value       = module.eks.oidc_provider_host
}

output "node_iam_role_name" {
  description = "Worker node role name. Karpenter needs this to build its instance profile."
  value       = module.eks.node_iam_role_name
}

output "kubeconfig_command" {
  description = "Command to point kubectl at this cluster."
  value       = module.eks.kubeconfig_command
}

output "audit_log_group_name" {
  description = "CloudWatch log group carrying the control plane audit log."
  value       = module.eks.cloudwatch_log_group_name
}

# ---------------------------------------------------------------------------
# The handoff to GitOps.
#
# These ARNs are the contract with gitops-argocd-platform. Each ArgoCD application
# annotates its service account with the matching ARN:
#
#   serviceAccount:
#     annotations:
#       eks.amazonaws.com/role-arn: <value from this map>
#
# If an annotation does not match the subject named in the trust policy, the controller
# fails with an opaque AccessDenied rather than anything that points at the real cause —
# which is why both sides are written down.
# ---------------------------------------------------------------------------

output "irsa_role_arns" {
  description = "IRSA role ARNs by controller. Consumed by the ArgoCD applications that install the controllers."
  value = {
    aws_load_balancer_controller = module.aws_load_balancer_controller_irsa.role_arn
    vpc_cni                      = module.vpc_cni_irsa.role_arn
    ebs_csi_driver               = module.ebs_csi_irsa.role_arn
    external_dns                 = try(module.external_dns_irsa[0].role_arn, null)
    cert_manager                 = try(module.cert_manager_irsa[0].role_arn, null)
  }
}

output "service_account_subjects" {
  description = "The Kubernetes service accounts each IRSA role trusts. The ArgoCD applications must create exactly these."
  value       = local.service_accounts
}
