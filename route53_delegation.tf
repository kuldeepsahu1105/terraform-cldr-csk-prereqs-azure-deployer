data "aws_route53_zone" "parent" {
  count = var.create_parent_dns_delegation && var.parent_dns_provider == "route53" ? 1 : 0

  name         = var.parent_dns_zone_name
  private_zone = false
}

resource "aws_route53_record" "delegation" {
  count = var.create_parent_dns_delegation && var.parent_dns_provider == "route53" ? 1 : 0

  zone_id         = data.aws_route53_zone.parent[0].zone_id
  name            = local.public_dns_zone_name
  type            = "NS"
  ttl             = 300
  records         = module.dns.public_zone_name_servers
  allow_overwrite = false

  lifecycle {
    precondition {
      condition = (
        !data.aws_route53_zone.parent[0].private_zone &&
        endswith(lower(trimsuffix(local.public_dns_zone_name, ".")), ".${lower(trimsuffix(data.aws_route53_zone.parent[0].name, "."))}")
      )
      error_message = "The public child zone must be strictly below the selected public Route 53 parent zone."
    }
  }
}
