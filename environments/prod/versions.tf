terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # Replace `bucket` with the state_bucket_name output from the network foundation's
  # bootstrap layer. Same bucket, distinct key prefix.
  backend "s3" {
    bucket         = "tfstate-CHANGEME-123456789012"
    key            = "eks-platform/prod/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "terraform-state-locks"
    encrypt        = true
  }
}
