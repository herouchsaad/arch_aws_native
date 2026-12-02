terraform {
  required_version = ">= 1.10"
  backend "s3" {
    bucket       = "saad-eks-tfstate-022071340522"
    key          = "k3s-platform/terraform.tfstate"
    region       = "eu-west-1"
    use_lockfile = true
  }
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "eu-west-1"
}
