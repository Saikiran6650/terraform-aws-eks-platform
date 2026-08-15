/**
 * EKS platform composition.
 *
 * Scope boundary — this is the decision that shapes the whole repository:
 *
 *   Terraform owns everything on the AWS side of the line: the cluster, node groups, the
 *   OIDC provider, EKS-managed addons, and one IRSA role per controller.
 *
 *   Terraform does NOT install the controllers themselves. No `helm_release`, no
 *   `kubernetes_manifest`.
 *
 * The reason is the provider-configuration bootstrap problem. A `helm` or `kubernetes`
 * provider configured from `module.eks.cluster_endpoint` cannot be initialised until the
 * cluster exists, so the first apply fails and the workaround is a two-phase apply or a
 * `-target` — both of which turn a reproducible pipeline into a runbook with footnotes.
 * Worse, destroying the cluster then leaves Terraform holding Kubernetes resources whose
 * API server has gone.
 *
 * Controllers are installed by ArgoCD in gitops-argocd-platform instead. The IRSA role
 * ARNs are exported here, and the ArgoCD applications annotate their service accounts with
 * them. That keeps each tool doing what it is good at, and it means a controller upgrade
 * does not require a `terraform apply`.
 */

locals {
  cluster_name = "${var.name}-${var.environment}"
  is_production = var.environment == "prod"

  tags = merge(var.tags, {
    Platform    = var.name
    Environment = var.environment
  })

  # Kubernetes service accounts each controller runs as. These must match what the ArgoCD
  # applications create, or the trust policy names a subject that never presents itself and
  # the controller fails with an opaque AccessDenied.
  service_accounts = {
    aws_load_balancer_controller = "system:serviceaccount:kube-system:aws-load-balancer-controller"
    external_dns                 = "system:serviceaccount:kube-system:external-dns"
    cert_manager                 = "system:serviceaccount:cert-manager:cert-manager"
    ebs_csi_driver               = "system:serviceaccount:kube-system:ebs-csi-controller-sa"
    vpc_cni                      = "system:serviceaccount:kube-system:aws-node"
    cluster_autoscaler           = "system:serviceaccount:kube-system:cluster-autoscaler"
  }
}

data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ---------------------------------------------------------------------------
# Cluster
# ---------------------------------------------------------------------------

module "eks" {
  source = "git::https://github.com/Saikiran6650/terraform-modules-library.git//modules/eks?ref=v0.3.0"

  cluster_name       = local.cluster_name
  kubernetes_version = var.kubernetes_version
  is_production      = local.is_production

  # Control plane ENIs and nodes both live in the private tier. Nothing in this cluster
  # has a public IP; ingress arrives through load balancers in the public subnets.
  subnet_ids      = var.private_subnet_ids
  node_subnet_ids = var.private_subnet_ids

  endpoint_public_access = var.endpoint_public_access
  public_access_cidrs    = var.public_access_cidrs

  authentication_mode = "API"
  access_entries      = var.access_entries

  create_kms_key            = true
  enabled_cluster_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
  log_retention_days        = local.is_production ? 90 : 14

  node_groups = var.node_groups

  # The CNI gets its permissions through IRSA rather than the node role, so ENI
  # manipulation is not available to every pod on the node via IMDS.
  attach_cni_policy_to_node_role = false

  # Only addons that need no IRSA role are configured here.
  #
  # The two that do — vpc-cni and aws-ebs-csi-driver — are declared as separate
  # `aws_eks_addon` resources further down. Passing their role ARNs into this module call
  # would create a dependency cycle: the addon needs the IRSA role, the IRSA role needs the
  # cluster's OIDC provider, and the OIDC provider comes from this module. Terraform fails
  # with `Error: Cycle:` and no ordering resolves it, because the cycle is genuine.
  #
  # Splitting cluster creation from IRSA-dependent addon configuration breaks it:
  #   module.eks  →  module.*_irsa  →  aws_eks_addon.*
  cluster_addons = {
    coredns = {
      configuration_values = jsonencode({
        # Two replicas so DNS survives a node rotation. A single CoreDNS pod being
        # rescheduled produces cluster-wide resolution failures that look like everything
        # breaking at once.
        replicaCount = 2
      })
    }

    kube-proxy = {}

    # Pod Identity is the successor to IRSA. Installed so workloads can migrate to it
    # without a cluster change; IRSA remains in use here because it is what the controller
    # charts still expect.
    eks-pod-identity-agent = {}
  }

  tags = local.tags
}

# --- IRSA-dependent addons -------------------------------------------------
#
# Declared here rather than inside the eks module call, to break the cycle described above.
#
# On ordering: EKS installs default versions of vpc-cni and the EBS CSI driver when the
# cluster is created, so nodes can join before these resources exist. What these do is adopt
# those installations and attach the IRSA role, replacing the node role's permissions.

resource "aws_eks_addon" "vpc_cni" {
  cluster_name             = module.eks.cluster_name
  addon_name               = "vpc-cni"
  service_account_role_arn = module.vpc_cni_irsa.role_arn

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"
  preserve                    = true

  configuration_values = jsonencode({
    env = {
      # Prefix delegation raises pods-per-node substantially by assigning /28 prefixes
      # instead of individual secondary IPs. Without it a t3.large caps at 35 pods and the
      # cluster runs out of IP addresses long before it runs out of CPU.
      ENABLE_PREFIX_DELEGATION = "true"
      WARM_PREFIX_TARGET       = "1"
    }
  })

  tags = local.tags
}

resource "aws_eks_addon" "ebs_csi_driver" {
  cluster_name             = module.eks.cluster_name
  addon_name               = "aws-ebs-csi-driver"
  service_account_role_arn = module.ebs_csi_irsa.role_arn

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"
  preserve                    = true

  tags = local.tags
}

# ---------------------------------------------------------------------------
# IRSA roles
#
# Each is scoped to a single Kubernetes service account with StringEquals on the subject
# claim. A wildcard there would let every service account in the cluster assume the role,
# which is the most common and most damaging IRSA misconfiguration.
# ---------------------------------------------------------------------------

module "vpc_cni_irsa" {
  source = "git::https://github.com/Saikiran6650/terraform-modules-library.git//modules/iam-role?ref=v0.3.0"

  name        = "${local.cluster_name}-vpc-cni"
  description = "IRSA role for the VPC CNI, so ENI management is not granted to every pod on the node."

  oidc_provider_arn  = module.eks.oidc_provider_arn
  oidc_provider_host = module.eks.oidc_provider_host
  oidc_subjects      = [local.service_accounts.vpc_cni]

  managed_policy_arns = ["arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKS_CNI_Policy"]

  tags = local.tags
}

module "ebs_csi_irsa" {
  source = "git::https://github.com/Saikiran6650/terraform-modules-library.git//modules/iam-role?ref=v0.3.0"

  name        = "${local.cluster_name}-ebs-csi"
  description = "IRSA role for the EBS CSI driver, which provisions and attaches volumes for PersistentVolumeClaims."

  oidc_provider_arn  = module.eks.oidc_provider_arn
  oidc_provider_host = module.eks.oidc_provider_host
  oidc_subjects      = [local.service_accounts.ebs_csi_driver]

  managed_policy_arns = ["arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"]

  tags = local.tags
}

# --- AWS Load Balancer Controller ------------------------------------------
#
# The controller creates and manages ALBs and NLBs in response to Ingress and Service
# objects. Its permission set is unavoidably broad — it must be able to create load
# balancers, target groups and listeners — so the policy is scoped by tag where AWS
# supports it rather than left as a blanket allow.

data "aws_iam_policy_document" "aws_load_balancer_controller" {
  statement {
    sid    = "DescribeEverything"
    effect = "Allow"

    # Describe calls cannot be resource-scoped in EC2 or ELB. This is a read-only grant.
    actions = [
      "ec2:DescribeAccountAttributes",
      "ec2:DescribeAddresses",
      "ec2:DescribeAvailabilityZones",
      "ec2:DescribeInternetGateways",
      "ec2:DescribeVpcs",
      "ec2:DescribeSubnets",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeInstances",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeTags",
      "ec2:GetCoipPoolUsage",
      "ec2:DescribeCoipPools",
      "elasticloadbalancing:Describe*",
      "acm:ListCertificates",
      "acm:DescribeCertificate",
      "iam:ListServerCertificates",
      "iam:GetServerCertificate",
      "cognito-idp:DescribeUserPoolClient",
      "waf-regional:GetWebACL",
      "waf-regional:GetWebACLForResource",
      "wafv2:GetWebACL",
      "wafv2:GetWebACLForResource",
      "shield:GetSubscriptionState",
      "shield:DescribeProtection",
    ]

    resources = ["*"]
  }

  statement {
    sid    = "ManageLoadBalancers"
    effect = "Allow"

    actions = [
      "elasticloadbalancing:CreateListener",
      "elasticloadbalancing:CreateLoadBalancer",
      "elasticloadbalancing:CreateRule",
      "elasticloadbalancing:CreateTargetGroup",
      "elasticloadbalancing:DeleteListener",
      "elasticloadbalancing:DeleteLoadBalancer",
      "elasticloadbalancing:DeleteRule",
      "elasticloadbalancing:DeleteTargetGroup",
      "elasticloadbalancing:DeregisterTargets",
      "elasticloadbalancing:ModifyListener",
      "elasticloadbalancing:ModifyLoadBalancerAttributes",
      "elasticloadbalancing:ModifyRule",
      "elasticloadbalancing:ModifyTargetGroup",
      "elasticloadbalancing:ModifyTargetGroupAttributes",
      "elasticloadbalancing:RegisterTargets",
      "elasticloadbalancing:SetIpAddressType",
      "elasticloadbalancing:SetSecurityGroups",
      "elasticloadbalancing:SetSubnets",
      "elasticloadbalancing:SetWebAcl",
      "elasticloadbalancing:AddTags",
      "elasticloadbalancing:RemoveTags",
      "elasticloadbalancing:AddListenerCertificates",
      "elasticloadbalancing:RemoveListenerCertificates",
    ]

    resources = ["*"]

    # Scoped to load balancers this cluster owns. Without the condition the controller can
    # modify or delete any load balancer in the account, including ones belonging to the
    # three-tier app stack.
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/elbv2.k8s.aws/cluster"
      values   = [local.cluster_name]
    }
  }

  # Creation cannot be tag-scoped on the resource, because the resource does not exist yet.
  # It is instead scoped on the tags being applied at creation.
  statement {
    sid    = "CreateTaggedResources"
    effect = "Allow"

    actions = [
      "elasticloadbalancing:CreateLoadBalancer",
      "elasticloadbalancing:CreateTargetGroup",
    ]

    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/elbv2.k8s.aws/cluster"
      values   = [local.cluster_name]
    }
  }

  statement {
    sid    = "ManageSecurityGroups"
    effect = "Allow"

    actions = [
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:DeleteSecurityGroup",
    ]

    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/elbv2.k8s.aws/cluster"
      values   = [local.cluster_name]
    }
  }

  statement {
    sid       = "CreateSecurityGroups"
    effect    = "Allow"
    actions   = ["ec2:CreateSecurityGroup", "ec2:CreateTags"]
    resources = ["*"]
  }
}

module "aws_load_balancer_controller_irsa" {
  source = "git::https://github.com/Saikiran6650/terraform-modules-library.git//modules/iam-role?ref=v0.3.0"

  name        = "${local.cluster_name}-aws-lb-controller"
  description = "IRSA role for the AWS Load Balancer Controller, scoped by cluster tag where AWS supports it."

  oidc_provider_arn  = module.eks.oidc_provider_arn
  oidc_provider_host = module.eks.oidc_provider_host
  oidc_subjects      = [local.service_accounts.aws_load_balancer_controller]

  inline_policies = {
    controller = data.aws_iam_policy_document.aws_load_balancer_controller.json
  }

  tags = local.tags
}

# --- ExternalDNS -----------------------------------------------------------

data "aws_iam_policy_document" "external_dns" {
  statement {
    sid    = "ChangeRecordSets"
    effect = "Allow"

    actions = ["route53:ChangeResourceRecordSets"]

    # Scoped to the specific hosted zones this cluster manages. Unscoped, a bug or a
    # compromised controller can rewrite every DNS record in the account — which is a
    # complete traffic hijack, not merely an outage.
    resources = [
      for zone_id in var.route53_zone_ids :
      "arn:${data.aws_partition.current.partition}:route53:::hostedzone/${zone_id}"
    ]
  }

  statement {
    sid       = "ListZonesAndRecords"
    effect    = "Allow"
    actions   = ["route53:ListHostedZones", "route53:ListResourceRecordSets", "route53:ListTagsForResource"]
    resources = ["*"]
  }
}

module "external_dns_irsa" {
  count = length(var.route53_zone_ids) > 0 ? 1 : 0

  source = "git::https://github.com/Saikiran6650/terraform-modules-library.git//modules/iam-role?ref=v0.3.0"

  name        = "${local.cluster_name}-external-dns"
  description = "IRSA role for ExternalDNS, scoped to the hosted zones this cluster manages."

  oidc_provider_arn  = module.eks.oidc_provider_arn
  oidc_provider_host = module.eks.oidc_provider_host
  oidc_subjects      = [local.service_accounts.external_dns]

  inline_policies = {
    external_dns = data.aws_iam_policy_document.external_dns.json
  }

  tags = local.tags
}

# --- cert-manager ----------------------------------------------------------

data "aws_iam_policy_document" "cert_manager" {
  statement {
    sid       = "SolveDns01Challenge"
    effect    = "Allow"
    actions   = ["route53:ChangeResourceRecordSets"]
    resources = [
      for zone_id in var.route53_zone_ids :
      "arn:${data.aws_partition.current.partition}:route53:::hostedzone/${zone_id}"
    ]

    # cert-manager only ever needs to write the ACME challenge record. Restricting it to
    # TXT records means a compromised cert-manager cannot repoint an A record at an
    # attacker-controlled address.
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "route53:ChangeResourceRecordSetsRecordTypes"
      values   = ["TXT"]
    }
  }

  statement {
    sid       = "DiscoverZones"
    effect    = "Allow"
    actions   = ["route53:GetChange", "route53:ListHostedZonesByName"]
    resources = ["*"]
  }
}

module "cert_manager_irsa" {
  count = length(var.route53_zone_ids) > 0 ? 1 : 0

  source = "git::https://github.com/Saikiran6650/terraform-modules-library.git//modules/iam-role?ref=v0.3.0"

  name        = "${local.cluster_name}-cert-manager"
  description = "IRSA role for cert-manager DNS-01 challenges. Restricted to TXT records so it cannot repoint A records."

  oidc_provider_arn  = module.eks.oidc_provider_arn
  oidc_provider_host = module.eks.oidc_provider_host
  oidc_subjects      = [local.service_accounts.cert_manager]

  inline_policies = {
    cert_manager = data.aws_iam_policy_document.cert_manager.json
  }

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Node security group rules
#
# EKS creates a cluster security group that permits all traffic between its own members,
# which covers node-to-node and node-to-control-plane. What it does not cover is ingress
# from load balancers created by the AWS LB Controller, because those get their own groups.
# The controller manages that itself when it has permission to, which the IRSA policy above
# grants — so no static rule is created here.
#
# The one rule worth declaring is egress for pulling images and reaching AWS APIs.
# ---------------------------------------------------------------------------

resource "aws_vpc_security_group_egress_rule" "nodes_https" {
  security_group_id = module.eks.cluster_security_group_id
  description       = "HTTPS to AWS APIs, container registries and package repositories via NAT"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"

  tags = merge(local.tags, { Name = "${local.cluster_name}-nodes-https" })
}

resource "aws_vpc_security_group_egress_rule" "nodes_dns" {
  security_group_id = module.eks.cluster_security_group_id
  description       = "DNS resolution to the VPC resolver"
  ip_protocol       = "udp"
  from_port         = 53
  to_port           = 53
  cidr_ipv4         = var.vpc_cidr_block

  tags = merge(local.tags, { Name = "${local.cluster_name}-nodes-dns" })
}
