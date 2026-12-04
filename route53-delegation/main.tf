terraform {
  required_version = ">= 1.9.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]
}

data "aws_route53_zone" "parent" {
  zone_id      = var.parent_zone_id
  private_zone = false
}

resource "aws_route53_record" "delegation" {
  zone_id         = data.aws_route53_zone.parent.zone_id
  name            = var.child_zone_name
  type            = "NS"
  ttl             = 300
  records         = var.child_name_servers
  allow_overwrite = false

  lifecycle {
    precondition {
      condition = (
        !data.aws_route53_zone.parent.private_zone &&
        endswith(lower(trimsuffix(var.child_zone_name, ".")), ".${lower(trimsuffix(data.aws_route53_zone.parent.name, "."))}")
      )
      error_message = "The child zone must be strictly below the specified public Route 53 parent zone."
    }
  }
}

output "delegation_fqdn" {
  description = "Route 53 child NS record managed by this state."
  value       = aws_route53_record.delegation.fqdn
}
