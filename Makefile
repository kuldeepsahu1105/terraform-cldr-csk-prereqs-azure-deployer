.PHONY: fmt fmt-check init validate test check docs

fmt:
	terraform fmt -recursive

fmt-check:
	terraform fmt -check -recursive

init:
	terraform init -backend=false

validate:
	terraform validate

test:
	terraform test

check: fmt-check validate test
	./scripts/check-repository.sh

docs:
	terraform-docs markdown table .
