terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }

    # Required transitively by the eks module, which reads the OIDC issuer's certificate
    # thumbprint. Declared here because Terraform resolves provider requirements across the
    # whole configuration, not per module.
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # No kubernetes or helm provider, deliberately. See the note at the top of main.tf:
  # a provider configured from cluster outputs cannot be initialised before the cluster
  # exists, which turns the first apply into a two-phase runbook.
}
