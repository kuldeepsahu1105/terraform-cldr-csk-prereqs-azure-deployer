.PHONY: fmt fmt-check init validate dashboard-test bootstrap-test dns-test test check docs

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

bootstrap-test:
	python3 tests/test_admin_vm_bootstrap.py

dns-test:
	bash tests/ccf-dns-azure.sh

test: dashboard-test bootstrap-test dns-test
	terraform test

check: fmt-check validate test
	./scripts/check-repository.sh

docs:
	terraform-docs markdown table .
