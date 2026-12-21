# Security review: inbound CIDR guardrails

Reviewed on 2026-12-19.

## Scope and method

Reviewed the inbound CIDR validation changes in `variables.tf`, their tests and
operator guidance, the rule wiring in `main.tf` and `modules/network/main.tf`,
and admin VM networking in `modules/admin/main.tf`. Validation expressions
were evaluated with Terraform; no live cloud configuration was inspected.
This was not a comprehensive repository audit: identity implementation,
credential handling, and scripts were not fully reviewed.

## Finding and resolution

**Medium: unrestricted IPv6 inbound CIDRs.** An IPv6 `/0` was accepted by
inbound source inputs; with an IPv6-reachable endpoint and applicable NSG
rules, this could allow traffic from any IPv6 address. Public ingress rules
allow all ports and protocols.

Root module validation now rejects IPv4 and IPv6 `/0` networks, including
noncanonical addresses with a `/0` prefix, in `public_ingress_cidrs`,
`admin_source_cidrs`, and `private_inbound_rules` Allow source prefixes.
Protective Deny rules may use `/0`. Destination prefixes and outbound routes are
unchanged. Existing Allow configurations using these sources must select
restricted networks before their next plan or apply.

## Remaining risks and limitations

- Private inbound rules may still accept wildcard or service-tag sources;
  Azure acceptance and effective exposure were not tested. Review every source
  and effective NSG, and do not assume rejecting `/0` prevents public access.
- The default workload identity roles are broad and may be subscription-scoped.
  Review and restrict roles and scope for the deployment. No credential
  compromise path or deployed role assignment was assessed.
- Root input validation does not constrain independent use of child modules,
  separately managed NSGs, or resources outside this Terraform configuration.
  Existing deployments are not modified until an operator applies changes.
