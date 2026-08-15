# terraform-aws-eks-platform

Production-shaped EKS clusters with IRSA, encrypted secrets, audit logging, and API-based
access control. Built from
[`terraform-modules-library`](https://github.com/Saikiran6650/terraform-modules-library),
deployed into
[`terraform-aws-network-foundation`](https://github.com/Saikiran6650/terraform-aws-network-foundation).

## Problem

A default EKS cluster is a cluster in name only. Secrets sit in etcd base64-encoded, there is
no audit log, access is governed by a ConfigMap that a single bad edit can lock everyone out
of, and every pod inherits the node role's AWS permissions — so least privilege at the
workload level is impossible.

None of that shows up until it matters. The cluster works fine right up to the incident where
you need to know who deleted the deployment and discover nobody was recording.

## Objective

A cluster where the boring, invisible things are already correct:

- **IRSA**, so a pod's AWS permissions belong to its service account rather than to every pod
  on the node
- **Envelope encryption** of Kubernetes secrets with a customer-managed KMS key
- **Audit logging** to CloudWatch with controlled retention
- **API access entries** instead of the aws-auth ConfigMap
- **IMDSv2 required** on every node
- **No SSH** — Session Manager only

## Scope boundary: where Terraform stops

Terraform owns the AWS side: cluster, node groups, OIDC provider, EKS-managed addons, and one
IRSA role per controller.

**Terraform does not install the controllers.** No `helm_release`, no `kubernetes_manifest`.

This is deliberate and it is the most consequential decision in the repository. A `helm` or
`kubernetes` provider configured from `module.eks.cluster_endpoint` cannot be initialised until
the cluster exists, so the first apply fails and the workaround is a two-phase apply or a
`-target` — both of which turn a reproducible pipeline into a runbook with footnotes. Worse,
destroying the cluster leaves Terraform holding Kubernetes resources whose API server has gone.

Controllers are installed by ArgoCD in `gitops-argocd-platform`. This repository exports the
IRSA role ARNs and the exact service account subjects they trust; the ArgoCD applications
annotate matching service accounts. A controller upgrade then never requires a
`terraform apply`.

```
terraform-aws-eks-platform            gitops-argocd-platform
  cluster, nodes, addons        ──▶     ArgoCD applications
  IRSA role ARNs                 ──▶     serviceAccount annotations
  service account subjects       ──▶     serviceAccount names
```

If an annotation does not match the subject named in the trust policy, the controller fails
with an opaque `AccessDenied` that points nowhere near the real cause. Both halves of the
contract are therefore written down, in `outputs.tf` here and consumed there.

## Architecture

```
        ┌─────────────────────────────────────────────────────────┐
        │  EKS control plane (AWS-managed)                        │
        │  • secrets encrypted with a customer-managed KMS key    │
        │  • api, audit, authenticator, controllerManager,        │
        │    scheduler logs → CloudWatch                          │
        │  • access entries (API mode), not aws-auth              │
        └───────────────────────┬─────────────────────────────────┘
                                │ cross-account ENIs in private subnets
        ┌───────────────────────▼─────────────────────────────────┐
        │  Managed node groups — private subnets, no public IPs   │
        │                                                          │
        │  prod:  system      2-4  on-demand, tainted             │
        │         application 3-12 on-demand, diversified types   │
        │  dev:   default     2-4  spot                           │
        │                                                          │
        │  IMDSv2 required · gp3 encrypted · SSM, no SSH           │
        └───────────────────────┬─────────────────────────────────┘
                                │
        ┌───────────────────────▼─────────────────────────────────┐
        │  IRSA — one role per controller, StringEquals on sub    │
        │  vpc-cni · ebs-csi · aws-lb-controller ·                │
        │  external-dns (TXT-scoped) · cert-manager (TXT-scoped)  │
        └─────────────────────────────────────────────────────────┘
```

## Design decisions

**The CNI policy is not on the node role.** `AmazonEKS_CNI_Policy` on the node role grants ENI
manipulation to every pod on the node via IMDS. It goes to an IRSA role for the `aws-node`
service account instead. This is the single clearest illustration of what IRSA is for.

**IMDS hop limit is 2, not 1.** A pod is one network hop further from IMDS than a process on
the host, so a limit of 1 breaks the CNI. Blocking pod access to IMDS entirely is better and
belongs in a NetworkPolicy or the CNI's own configuration, not in the launch template — noted
rather than silently compromised.

**`bootstrap_cluster_creator_admin_permissions` defaults to false.** In CI the creating
identity is a pipeline role. Silently making the pipeline a cluster admin is not a decision to
take implicitly; grant access explicitly through `access_entries`.

**Prefix delegation is on.** Without it a `t3.large` caps at 35 pods, and the cluster runs out
of IPs long before it runs out of CPU. With it, the CNI assigns `/28` prefixes instead of
individual secondary addresses.

**CoreDNS runs two replicas.** A single CoreDNS pod being rescheduled produces cluster-wide
resolution failures that look like everything breaking simultaneously.

**Production has a tainted system node group.** Platform controllers land there; application
workloads do not. A runaway deployment then cannot starve the CNI, CoreDNS or the load
balancer controller of capacity — which is the failure that turns one bad deploy into a
cluster-wide outage. Dev skips it: it doubles idle cost, and dev has too little running for
contention to be real.

**Production application nodes are on-demand, dev is spot.** Spot interruption is a two-minute
warning. That is fine for a dev cluster and not fine for a request-serving tier without
explicit handling, which does not exist yet. Production instance types are diversified across
`m6i`, `m6a` and `m5` so a capacity shortage in one family does not block scaling.

**cert-manager is restricted to TXT records.** It only ever needs to write the ACME DNS-01
challenge record. Without the condition, a compromised cert-manager could repoint an A record
at an attacker-controlled address — a full traffic hijack rather than a certificate problem.

**The load balancer controller policy is tag-scoped.** Its permissions are unavoidably broad,
so mutating actions carry a condition on `elbv2.k8s.aws/cluster`. Unscoped, the controller
could delete the three-tier app's load balancer.

**The API endpoint is public but CIDR-restricted, and production refuses `0.0.0.0/0`.** A
fully private endpoint is more secure and carries a real cost: kubectl and CI then need VPN,
Direct Connect or a bastion. That cost should be chosen, not inherited — so the module makes
it an explicit input with a production interlock rather than a silent default.

## Prerequisites

1. `terraform-aws-network-foundation` applied — this reads its VPC and private subnets
2. `terraform-modules-library` tagged **`v0.3.0`** (adds the `eks` module)
3. Terraform >= 1.6

The VPC module already tags public subnets `kubernetes.io/role/elb` and private subnets
`kubernetes.io/role/internal-elb`, which is how the load balancer controller discovers where
to place load balancers. That was built in Phase 1.1 for this moment.

## Setup

```bash
# after replacing the placeholder bucket in versions.tf
terraform -chdir=environments/dev init
terraform -chdir=environments/dev plan

# once applied
$(terraform -chdir=environments/dev output -raw kubeconfig_command)
kubectl get nodes
```

Normally through a pull request: CI plans both environments and posts the diffs; merging to
`main` applies dev, then waits for a reviewer before prod.

## Cost

Approximate `us-east-1` list prices at idle, excluding data transfer and the network
foundation's NAT gateways.

| | dev | prod |
|---|---|---|
| Control plane | $73/mo | $73/mo |
| Nodes | 2 × t3.large spot ≈ $30/mo | 2 × t3.large + 3 × m6i.large on-demand ≈ $330/mo |
| EBS | ~$10/mo | ~$40/mo |
| CloudWatch logs | volume-dependent, 14d | volume-dependent, 90d |
| KMS | $1/mo per key | $1/mo per key |
| **Approximate total** | **~$115/mo** | **~$450/mo** |

The control plane is $73/month whether the cluster is busy or idle, and it is charged per
cluster — which is the main argument against giving every environment its own.

**Nothing here has been applied.** These are list-price estimates, not an observed bill.

## Upgrades

EKS supports roughly 14 months of standard support per minor version, then charges extended
support fees. The upgrade path:

1. Bump `kubernetes_version` in `environments/dev` and merge. The control plane upgrades
   first, then node groups roll with `max_unavailable_percentage`.
2. Verify: `kubectl get nodes` shows the new version, workloads are healthy, and no deprecated
   API is in use (`kubectl get --raw /metrics | grep apiserver_requested_deprecated_apis`).
3. Bump prod and merge. The required reviewer on the `prod` Environment is the last point at
   which the upgrade can be stopped — **EKS has no downgrade path**, so a bad upgrade is
   resolved by fixing forward or by rebuilding the cluster.

Addon versions are left unpinned by default so they track the Kubernetes version. Pin them
once the cluster carries anything that matters.

## Troubleshooting

**Nodes join then go `NotReady`** — usually the CNI. Check `kubectl -n kube-system logs -l k8s-app=aws-node`.
If it reports `AccessDenied`, the `aws-node` service account annotation does not match the IRSA
trust policy subject; compare against the `service_account_subjects` output.

**A controller reports `AccessDenied` with no useful detail** — the same cause. IRSA failures
are almost always a subject mismatch between the annotation and the trust policy.

**`error: You must be logged in to the server (Unauthorized)`** — the IAM identity has no
access entry. `bootstrap_cluster_creator_admin_permissions` is false by design, so even the
identity that created the cluster needs an explicit entry.

**Pods stuck `Pending` with no scheduling errors** — IP exhaustion. Prefix delegation is on,
but a `/20` private subnet still has a ceiling. Check available addresses per subnet.

**`terraform destroy` hangs on the VPC** — the load balancer controller created ALBs and
security groups Terraform does not know about. Delete the Kubernetes Services and Ingresses
first, let the controller clean up, then destroy.

## Known limitations

- **Never applied.** No `terraform apply` has been run against a real account. All validation
  is static: structural checks, reference resolution, module cycle detection. Nothing here
  claims to have run.
- **No Karpenter.** Managed node groups only. Karpenter is a better answer for bin-packing and
  cost, and it needs its own IRSA role, an instance profile and a set of NodePool CRDs — which
  belongs with the GitOps repository that can install CRDs.
- **No private-only API endpoint path.** Supported by the module, but no bastion or VPN is
  built here to make it usable.
- **No NetworkPolicy enforcement.** The VPC CNI supports it from 1.14; nothing enables it yet.
  Pod-to-pod traffic is currently unrestricted.
- **No cluster autoscaler or Karpenter**, so node groups scale only when changed in code.
- **Single AWS account**, inherited from the network foundation.

## License

MIT — see [LICENSE](LICENSE).
