variable "environment" {
  type        = string
  description = "staging or production"
  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be staging or production."
  }
}

variable "region" {
  type    = string
  default = "ap-south-1"
}

variable "instance_type" {
  type    = string
  default = "t3.micro"
}

variable "log_retention_days" {
  type    = number
  default = 14
}

variable "image_ref" {
  type        = string
  description = "Image the instance runs on first boot; later releases come from CD."
}

variable "github_subject_prefix" {
  type        = string
  description = "OIDC subject prefix, e.g. repo:owner@123/name@456"
}
