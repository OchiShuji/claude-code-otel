variable "region" {
  description = "AWS region"
  type        = string
  default     = "ap-northeast-1"
}

variable "pj_name" {
  description = "Project name"
  type        = string
  default     = "sandbox"
}

variable "ami_name" {
  description = "AMI name"
  type        = string
  default     = "ami-03598bf9d15814511"
}

variable "subnet_count" {
  description = "Number of subnets created in VPC"
  type        = string
  default     = "1"
}

variable "public_subnet_count" {
  description = "Number of public subnets (ALB requires >= 2 AZs)"
  type        = number
  default     = 2
  validation {
    condition     = var.public_subnet_count >= 2 && var.public_subnet_count <= 3
    error_message = "public_subnet_count must be 2 or 3 (ALB requires at least 2 AZs)."
  }
}

variable "otlp_http_port" {
  description = "OTLP/HTTP receiver port on the collector"
  type        = number
  default     = 4318
}

variable "otel_health_check_port" {
  description = "Collector health_check extension port"
  type        = number
  default     = 13133
}
