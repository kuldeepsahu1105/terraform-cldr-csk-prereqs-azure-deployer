.PHONY: fmt fmt-check init validate check docs

fmt:
	terraform fmt -recursive

fmt-check:
	terraform fmt -check -recursive

init:
	terraform init -backend=false

validate:
	terraform validate

check: fmt-check validate
	./scripts/check-repository.sh

docs:
	terraform-docs markdown table .
