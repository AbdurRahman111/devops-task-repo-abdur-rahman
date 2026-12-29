terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # bucket and key are passed at init time, one state file per environment.
  backend "s3" {
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true # S3 native state locking
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project     = "devops-task"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
