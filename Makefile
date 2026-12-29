.PHONY: fmt fmt-check init validate dashboard-test bootstrap-test dns-test route53-test test check docs cost-report test-cost-report yaml-test teardown-test tag-upgrade-test plan apply

PYTHON ?= python3
PREFIX ?=
INVENTORY ?=
PRICES ?=
COST_CONFIG ?=
BILLING ?=
YAML_CONFIG ?=
PLAN_FILE ?=
TF ?= terraform
export PREFIX YAML_CONFIG PLAN_FILE TF

.DEFAULT_GOAL := help

.PHONY: help man
help:
	@bash scripts/man.sh

man:
	@bash scripts/man.sh "$(TOPIC)"

fmt:
	terraform fmt -recursive

fmt-check:
	terraform fmt -check -recursive

init:
	terraform init -backend=false

validate:
	terraform validate

plan:
	@$(PYTHON) scripts/yaml_workflow.py plan

apply:
	@$(PYTHON) scripts/yaml_workflow.py apply

dashboard-test:
	python3 dashboards/grafana/validate.py

bootstrap-test:
	python3 tests/test_admin_vm_bootstrap.py

yaml-test:
	$(PYTHON) -m unittest discover -s tests -p 'test_yaml_workflow.py' -v

teardown-test:
	$(PYTHON) -m unittest discover -s tests -p 'test_teardown_override.py' -v

tag-upgrade-test:
	$(PYTHON) -m unittest discover -s tests -p 'test_private_tag_upgrade.py' -v

dns-test:
	bash tests/ccf-dns-azure.sh
	bash tests/ccf-dns-route53.sh

route53-test:
	terraform -chdir=route53-delegation init -backend=false -input=false
	terraform -chdir=route53-delegation validate
	terraform -chdir=route53-delegation test

test: dashboard-test bootstrap-test dns-test test-cost-report yaml-test teardown-test tag-upgrade-test
	terraform test

check: fmt-check validate test
	./scripts/check-repository.sh

docs:
	terraform-docs markdown table .

cost-report:
	@test -n "$(PREFIX)" && test -n "$(INVENTORY)" && test -n "$(PRICES)" && test -n "$(COST_CONFIG)" || \
		{ echo "Required: PREFIX, INVENTORY, PRICES, COST_CONFIG (see docs/cost-report.md)" >&2; exit 2; }
	@case "$(PREFIX)" in *[!a-zA-Z0-9_-]*|.|..) echo "Invalid artifact PREFIX" >&2; exit 2;; esac
	@$(PYTHON) scripts/cost_report.py --inventory "$(INVENTORY)" --prices "$(PRICES)" \
		--config "$(COST_CONFIG)" $(if $(BILLING),--billing "$(BILLING)",) \
		--output "$(PREFIX)-cost-report-v1"

test-cost-report:
	@$(PYTHON) -m unittest discover -s tests -p 'test_cost_report.py' -v
