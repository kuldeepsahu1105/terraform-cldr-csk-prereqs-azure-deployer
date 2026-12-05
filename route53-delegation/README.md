# Optional Route 53 parent delegation

This is a separate Terraform root and state, never run by the Azure deployment.
It manages only an NS record in an explicitly specified existing public hosted
zone. Authenticate with the normal AWS provider credential chain; do not put
credentials in tfvars or commit state. The provider enforces the specified AWS
account. Grant access only to the intended parent zone and NS change.

The Azure root also enables Route 53 delegation by default. Set
`create_parent_dns_delegation = false` there when this separate state manages
the delegation; never manage the same record from both states.

After applying the Azure root, obtain `public_dns_zone_name` and
`public_dns_name_servers` from `terraform output` (also in the non-secret
prerequisites JSON). Configure a protected backend for this separate state and
provide the following non-secret values in a local, untracked variable file:

```hcl
aws_region         = "us-east-1"
aws_account_id     = "123456789012"
parent_zone_id     = "Z123456"
child_zone_name    = "test.example.com"
child_name_servers = ["ns1.example.net", "ns2.example.net"]
```

Replace every example with the actual AWS account, public parent zone ID and
Azure outputs. Run `terraform -chdir=route53-delegation init`, then plan with
`terraform -chdir=route53-delegation plan -var-file=<absolute-path-to-tfvars>`.
Apply only after reviewing the plan and confirming ownership. The child must
be strictly below the selected public parent. Creation uses Route 53 CREATE,
not UPSERT: an existing NS record causes an error rather than being adopted or
overwritten. Do not import an existing record without an approved ownership
transfer. Once managed, Terraform owns that record and can update or delete it.

This state is independent of Azure: remove the delegation before destroying the
Azure zone, and update it after any Azure name-server changes. Destroying this
root removes its NS record and interrupts delegated resolution; destroying the
Azure root first leaves a stale delegation. Neither operation cleans up the
other state automatically.

Run the isolated, mocked configuration tests with `make route53-test` from the
repository root. They do not authenticate to AWS or create records.
