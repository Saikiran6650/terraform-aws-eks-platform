output "cluster_name" {
  description = "Name of the cluster."
  value       = module.platform.cluster_name
}

output "cluster_endpoint" {
  description = "Kubernetes API endpoint."
  value       = module.platform.cluster_endpoint
}

output "cluster_version" {
  description = "Kubernetes minor version currently running."
  value       = module.platform.cluster_version
}

output "oidc_provider_arn" {
  description = "IAM OIDC provider ARN, for creating further IRSA roles for application workloads."
  value       = module.platform.oidc_provider_arn
}

output "oidc_provider_host" {
  description = "OIDC issuer without the scheme, for building IRSA trust condition keys."
  value       = module.platform.oidc_provider_host
}

output "irsa_role_arns" {
  description = "IRSA role ARNs by controller. Consumed by gitops-argocd-platform."
  value       = module.platform.irsa_role_arns
}

output "service_account_subjects" {
  description = "Kubernetes service accounts each IRSA role trusts. The GitOps applications must create exactly these."
  value       = module.platform.service_account_subjects
}

output "node_iam_role_name" {
  description = "Worker node role name, needed by Karpenter."
  value       = module.platform.node_iam_role_name
}

output "kubeconfig_command" {
  description = "Command to point kubectl at this cluster."
  value       = module.platform.kubeconfig_command
}

output "audit_log_group_name" {
  description = "CloudWatch log group carrying the control plane audit log."
  value       = module.platform.audit_log_group_name
}
