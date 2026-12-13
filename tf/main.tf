terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 4.67.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = ">= 4.0.0"
    }
    local = {
      source  = "hashicorp/local"
      version = ">= 2.4.0"
    }
  }
  required_version = ">= 1.4.2"
}

provider "aws" {}

module "sandbox_with_private_subnet" {
  # モジュールのパスを記載する
  source = "./modules/private"
}

output "otlp_endpoint" {
  value = module.sandbox_with_private_subnet.otlp_endpoint
}

output "ca_cert_path" {
  value = module.sandbox_with_private_subnet.ca_cert_path
}
