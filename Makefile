.PHONY: fmt fmt-check init validate test cost-test cost-report check docs

PYTHON ?= python3
COST_TERRAFORM_JSON ?= artifacts/costs/terraform-show.json
COST_CONFIG ?= artifacts/costs/config.json
COST_PRICES ?=
COST_BILLING ?=
COST_SKUS ?=
COST_OUTPUT_PREFIX ?= artifacts/costs/prereqs-cost-report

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

cost-test:
	$(PYTHON) -m unittest discover -s tests -p 'test_cost_report.py'

cost-report:
	$(PYTHON) scripts/cost_report.py \
		--terraform-json "$(COST_TERRAFORM_JSON)" \
		--config "$(COST_CONFIG)" \
		$(if $(COST_PRICES),--prices "$(COST_PRICES)") \
		$(if $(COST_BILLING),--billing-csv "$(COST_BILLING)") \
		$(if $(COST_SKUS),--sku-inventory "$(COST_SKUS)") \
		--output-prefix "$(COST_OUTPUT_PREFIX)"

check: fmt-check validate test
	./scripts/check-repository.sh

docs:
	terraform-docs markdown table .
