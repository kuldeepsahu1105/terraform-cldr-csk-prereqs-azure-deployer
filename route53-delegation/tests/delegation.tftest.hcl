mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = {
      zone_id      = "Z123456"
      name         = "example.com."
      private_zone = false
    }
  }
}

variables {
  aws_region         = "us-east-1"
  aws_account_id     = "123456789012"
  parent_zone_id     = "Z123456"
  child_zone_name    = "ccfazure.test.example.com"
  child_name_servers = ["ns1.example.net", "ns2.example.net"]
}

run "delegates_only_the_explicit_child" {
  command = plan

  assert {
    condition = (
      aws_route53_record.delegation.name == "ccfazure.test.example.com" &&
      aws_route53_record.delegation.type == "NS" &&
      !aws_route53_record.delegation.allow_overwrite &&
      aws_route53_record.delegation.records == var.child_name_servers
    )
    error_message = "The record must delegate only the requested child without overwriting existing records."
  }
}

run "rejects_unrelated_parent" {
  command = plan
  variables {
    child_zone_name = "ccfazure.test.other.example"
  }
  expect_failures = [aws_route53_record.delegation]
}
run "rejects_missing_nameservers" {
  command = plan
  variables {
    child_name_servers = []
  }
  expect_failures = [var.child_name_servers]
}

run "rejects_parent_apex" {
  command = plan
  variables {
    child_zone_name = "example.com"
  }
  expect_failures = [aws_route53_record.delegation]
}
