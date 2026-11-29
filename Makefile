PYTHON ?= .venv/bin/python
RUFF ?= .venv/bin/ruff
TERRAFORM ?= terraform

.PHONY: setup test lint typecheck demo dbt-check check terraform-check
setup:
	python3 -m venv .venv
	$(PYTHON) -m pip install -r requirements.lock
	$(PYTHON) -m pip install --no-deps -e .
test:
	$(PYTHON) -m pytest -q
lint:
	$(RUFF) check src tests scripts
	$(RUFF) format --check src tests scripts
typecheck:
	$(PYTHON) -m mypy

demo:
	PYTHONPATH=src $(PYTHON) -m retail_pipeline.cli

dbt-check:
	PATH="$(CURDIR)/.venv/bin:$(PATH)" PYTHONPATH=src $(PYTHON) scripts/check_dbt.py

terraform-check:
	$(TERRAFORM) -chdir=infra fmt -check
	$(TERRAFORM) -chdir=infra init -backend=false
	$(TERRAFORM) -chdir=infra validate

check: lint typecheck test demo dbt-check
