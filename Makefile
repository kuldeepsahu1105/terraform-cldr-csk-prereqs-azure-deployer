.PHONY: fmt fmt-check init validate dashboard-test test check docs

fmt:
	terraform fmt -recursive

fmt-check:
	terraform fmt -check -recursive

init:
	terraform init -backend=false

validate:
	terraform validate

dashboard-test:
	python3 dashboards/grafana/validate.py

test: dashboard-test
	terraform test

check: fmt-check validate test
	./scripts/check-repository.sh

docs:
	terraform-docs markdown table .
