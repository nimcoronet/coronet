# Coronet Makefile - GNU make wrapper around the existing workflows.
#
# It complements the nimble tasks (nimble test / ui / release / dist), which stay
# unchanged and keep working. `make help` is the default goal and lists every
# target below together with its ## description.
#
# Common overrides (make <target> VAR=value):
#   NIM NIMFLAGS NIMBLE NPM MKDOCS   tool locations / extra compiler flags
#   DATA_DIR HTTP ARGS               make dev
#   TENANTS_ROOT DOMAIN ARGS         make dev-tenants
#   JOBS                            make test (parallel suite compiles)
#   T                               make test-one (suite name, e.g. T=test_records)
#   E2E_NB_BIN                      make e2e (Coronet binary under test)

NIM          ?= nim
NIMFLAGS     ?=
NIMBLE       ?= nimble
NPM          ?= npm
MKDOCS       ?= mkdocs

# coronet's own default data directory (see: coronet help)
DATA_DIR     ?= data
HTTP         ?= 127.0.0.1:8090
# extra serve flags, e.g. make dev ARGS=--anonymousAuth=users
ARGS         ?=
TENANTS_ROOT ?= tenants
DOMAIN       ?= localhost
# empty: tests/run_all.sh defaults to nproc
JOBS         ?=
# suite name for make test-one
T            ?=
# the binary path tests/e2e/run.mjs expects
E2E_NB_BIN   ?= tmp/coronet-dev

# $(call need,TOOL,HINT) - fails the recipe with a helpful message when TOOL is
# missing. HINT must not contain commas. Use as: @$(call need,$(NIM),...)
need = command -v "$(1)" >/dev/null 2>&1 || { echo "make: '$(1)' is required but was not found in PATH$(if $(2), -- $(2))" >&2; exit 1; }

.DEFAULT_GOAL := help

help: ## Show this help (default goal)
	@echo "Coronet - make targets (run from the repository root)"
	@echo ""
	@grep -E '^[a-zA-Z0-9_.-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "Variables (make <target> VAR=value):"
	@echo "  dev          DATA_DIR=$(DATA_DIR)  HTTP=$(HTTP)  ARGS='<extra serve flags>'"
	@echo "  dev-tenants  TENANTS_ROOT=$(TENANTS_ROOT)  DOMAIN=$(DOMAIN)  ARGS='<extra flags>'"
	@echo "  test         JOBS='<parallel suite compiles>'      test-one  T=test_<suite>"
	@echo "  e2e          E2E_NB_BIN=$(E2E_NB_BIN)  (reference: tmp/pocketbase-ref or E2E_REF_BIN)"
	@echo "  tools        NIM='$(NIM)' NIMFLAGS='$(NIMFLAGS)' NIMBLE='$(NIMBLE)' NPM='$(NPM)' MKDOCS='$(MKDOCS)'"

build: ## Debug binary ./coronet (fast compile)
	@$(call need,$(NIM),install Nim 2.4+ then run 'nimble install -d')
	$(NIM) c $(NIMFLAGS) --hints:off --warnings:off --nimcache:tmp/nc/makefile/build -o:coronet src/coronet_main.nim

release: ## Optimized ./coronet (-d:release --opt:speed; UI embedded from committed src/coronet/ui_dist)
	@$(call need,$(NIM),install Nim 2.4+ then run 'nimble install -d')
	@test -f src/coronet/ui_dist/index.html || echo "make: note - src/coronet/ui_dist/index.html is missing so no dashboard will be embedded (build it with 'make ui' and re-run)"
	$(NIM) c -d:release --opt:speed $(NIMFLAGS) --hints:off --warnings:off --nimcache:tmp/nc/makefile/release -o:coronet src/coronet_main.nim

dist: ## Release binary dist/coronet-v<ver>-<os>-<cpu> (same as nimble dist)
	@$(call need,$(NIMBLE),install nimble from nim-lang.org)
	$(NIMBLE) dist

dev: build ## Debug build + ./coronet serve --dev (vars: DATA_DIR HTTP ARGS)
	./coronet serve --dev --dir=$(DATA_DIR) --http=$(HTTP) $(ARGS)

dev-tenants: build ## Debug build + ./coronet tenants serve --dev mode both (TENANTS_ROOT DOMAIN ARGS)
	./coronet tenants serve --mode=both --root=$(TENANTS_ROOT) --domain=$(DOMAIN) --dev --http=$(HTTP) $(ARGS)

ui: ## Rebuild the dashboard into src/coronet/ui_dist (same as nimble ui; commit the result)
	@$(call need,$(NPM),install Node.js 20+ for the dashboard)
	cd ui && $(NPM) install && $(NPM) run build

ui-dev: ## Dashboard Vite dev server on :5173 (proxies /api to 127.0.0.1:8090 - run 'make dev' first)
	@$(call need,$(NPM),install Node.js 20+ for the dashboard)
	cd ui && $(NPM) install && $(NPM) run dev

test: ## All unit suites via tests/run_all.sh (JOBS = parallel compiles)
	@$(call need,$(NIM),install Nim 2.4+ then run 'nimble install -d')
	JOBS="$(JOBS)" bash tests/run_all.sh

test-one: ## One unit suite: make test-one T=test_records
	@test -n "$(T)" || { echo "usage: make test-one T=test_<suite>   (e.g. make test-one T=test_records)"; exit 2; }
	@test -f "tests/$(T).nim" || { echo "make: no such suite: tests/$(T).nim"; exit 1; }
	@$(call need,$(NIM),install Nim 2.4+ then run 'nimble install -d')
	$(NIM) c -r $(NIMFLAGS) --hints:off --warnings:off --nimcache:tmp/nc/makefile/$(T) tests/$(T).nim

e2e: ## Differential JS SDK harness vs reference PocketBase (builds tmp/coronet-dev or E2E_NB_BIN)
	@$(call need,$(NIM),install Nim 2.4+ then run 'nimble install -d')
	@$(call need,node,install Node.js 18+)
	@if [ ! -x tmp/pocketbase-ref ] && [ -z "$$E2E_REF_BIN" ]; then \
		echo "make: tmp/pocketbase-ref is missing - building it with scripts/build-pocketbase-ref.sh (needs Go and network access)"; \
		bash scripts/build-pocketbase-ref.sh || exit 1; \
	fi
	@test -d tests/e2e/node_modules/pocketbase || { echo "make: tests/e2e/node_modules is missing - run (cd tests/e2e && npm ci) first" >&2; exit 1; }
	$(NIM) c -d:release --opt:speed $(NIMFLAGS) --hints:off --warnings:off --nimcache:tmp/nc/makefile/e2e -o:$(E2E_NB_BIN) src/coronet_main.nim
	E2E_NB_BIN=$(E2E_NB_BIN) node tests/e2e/run.mjs

# The two multi-tenant differential runs: identical to the e2e recipe (same
# build line, same reference side) except that the Coronet side is built into
# tmp/coronet-mte and run.mjs starts it as `coronet tenants serve` serving one
# tenant (E2E_TENANT_MODE; see tests/e2e/run.mjs).
e2e-tenants-prefix: ## Differential e2e with Coronet in multi-tenant prefix mode (/t/e2e)
	@$(call need,$(NIM),install Nim 2.4+ then run 'nimble install -d')
	@$(call need,node,install Node.js 18+)
	@if [ ! -x tmp/pocketbase-ref ] && [ -z "$$E2E_REF_BIN" ]; then \
		echo "make: tmp/pocketbase-ref is missing - building it with scripts/build-pocketbase-ref.sh (needs Go and network access)"; \
		bash scripts/build-pocketbase-ref.sh || exit 1; \
	fi
	@test -d tests/e2e/node_modules/pocketbase || { echo "make: tests/e2e/node_modules is missing - run (cd tests/e2e && npm ci) first" >&2; exit 1; }
	$(NIM) c -d:release --opt:speed $(NIMFLAGS) --hints:off --warnings:off --nimcache:tmp/nc/makefile/e2e-tenants-prefix -o:tmp/coronet-mte src/coronet_main.nim
	E2E_NB_BIN=tmp/coronet-mte E2E_TENANT_MODE=prefix node tests/e2e/run.mjs

e2e-tenants-subdomain: ## Differential e2e with Coronet in multi-tenant subdomain mode (e2e.localhost)
	@$(call need,$(NIM),install Nim 2.4+ then run 'nimble install -d')
	@$(call need,node,install Node.js 18+)
	@if [ ! -x tmp/pocketbase-ref ] && [ -z "$$E2E_REF_BIN" ]; then \
		echo "make: tmp/pocketbase-ref is missing - building it with scripts/build-pocketbase-ref.sh (needs Go and network access)"; \
		bash scripts/build-pocketbase-ref.sh || exit 1; \
	fi
	@test -d tests/e2e/node_modules/pocketbase || { echo "make: tests/e2e/node_modules is missing - run (cd tests/e2e && npm ci) first" >&2; exit 1; }
	$(NIM) c -d:release --opt:speed $(NIMFLAGS) --hints:off --warnings:off --nimcache:tmp/nc/makefile/e2e-tenants-subdomain -o:tmp/coronet-mte src/coronet_main.nim
	E2E_NB_BIN=tmp/coronet-mte E2E_TENANT_MODE=subdomain node tests/e2e/run.mjs

test-dart: ## Dart SDK smoke test (tests/dart/run.sh; needs dart + reference binary)
	bash tests/dart/run.sh

test-kotlin: ## Kotlin smoke test (tests/kotlin/run.sh; needs kotlinc + JDK + reference binary)
	bash tests/kotlin/run.sh

test-all: test e2e test-dart test-kotlin ## Everything: unit suites + e2e + Dart + Kotlin smokes

docs: ## Build the docs site (mkdocs build --strict into site/)
	@$(call need,$(MKDOCS),pip install -r docs/requirements.txt into a venv then set MKDOCS=<venv>/bin/mkdocs)
	$(MKDOCS) build --strict

docs-serve: ## Preview the docs site at http://127.0.0.1:8000/ (mkdocs serve)
	@$(call need,$(MKDOCS),pip install -r docs/requirements.txt into a venv then set MKDOCS=<venv>/bin/mkdocs)
	$(MKDOCS) serve

check: ## nim check the library and the binary entry point
	@$(call need,$(NIM),install Nim 2.4+ then run 'nimble install -d')
	$(NIM) check --hints:off $(NIMFLAGS) src/coronet.nim
	$(NIM) check --hints:off $(NIMFLAGS) src/coronet_main.nim

# Removes ONLY build outputs; never data directories (data/, pb_data/, tenants/),
# never tmp/pocketbase-ref or anything under tmp/ other than the caches below.
clean: ## Remove ./coronet dist/ tmp/nc tmp/testbin tmp/run_all_bin site/
	rm -rf coronet dist tmp/nc tmp/testbin tmp/run_all_bin site

.PHONY: help build release dist dev dev-tenants ui ui-dev test test-one e2e e2e-tenants-prefix e2e-tenants-subdomain test-dart test-kotlin test-all docs docs-serve check clean
