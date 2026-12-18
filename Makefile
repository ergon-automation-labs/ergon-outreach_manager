SCRIPTS_DIRECTORY ?= $(abspath $(CURDIR)/../scripts)
# Toolchain locations are machine-specific, so they are resolved per machine by
# the versioned resolver in the shared scripts dir (scripts/bot-helpers/portable.mk).
SCRIPTS_DIRECTORY ?= $(abspath $(CURDIR)/../scripts)
PORTABLE_MK := $(SCRIPTS_DIRECTORY)/portable.mk
ifneq ($(wildcard $(PORTABLE_MK)),)
include $(PORTABLE_MK)
else ifeq ($(strip $(MIX)),)
$(error mix: no portable resolver at $(PORTABLE_MK) and no MIX set — run `make install-helpers` in the elixir_bots monorepo, or pass MIX=/path/to/mix)
else
$(warning no portable resolver at $(PORTABLE_MK) — using MIX=$(MIX) as-is; run `make install-helpers` for portable resolution)
endif

.PHONY: setup help deps test credo dialyzer coverage check format clean release publish-release setup-hooks setup-db reset-db logs push-and-publish bump-version


# `make help` is rendered from the ## descriptions on the rules below, by the
# same fragment every bot uses. Nothing here is a second list of targets.
HELP_TITLE := Outreach Manager Bot
BOT_ARMY_HELP_MK := $(firstword $(wildcard \
  $(abspath $(CURDIR)/../bot_army_infra/make/help.mk) \
  $(abspath $(CURDIR)/../bots/bot_army_infra/make/help.mk)))
-include $(BOT_ARMY_HELP_MK)


##@ Setup commands
setup: init deps setup-hooks setup-db ## Set up project (deps.get + install git hooks + setup database)
	@echo "✓ Setup complete!"
	@echo ""
	@echo "Next steps:"
	@echo "  1. Configure .env with your database settings (if needed)"
	@echo "  2. Run: make test"
	@echo "  3. Start developing!"
	@echo ""

setup-hooks: ## Install git hooks for pre-push validation
	@git config core.hooksPath git-hooks
	@echo "✓ Git hooks installed (core.hooksPath = git-hooks)"

setup-db: ## Create and migrate test database (required for testing)
	@echo "Setting up test database..."
	@MIX_ENV=test $(MIX) ecto.create || true
	@MIX_ENV=test $(MIX) ecto.migrate
	@echo "✓ Test database created and migrations applied"

reset-db: ## Drop and recreate test database (useful for troubleshooting)
	@echo "⚠️  Resetting test database (dropping and recreating)..."
	@MIX_ENV=test $(MIX) ecto.drop || true
	@MIX_ENV=test $(MIX) ecto.create
	@MIX_ENV=test $(MIX) ecto.migrate
	@echo "✓ Test database reset complete"

init:
	@if [ ! -d .git ]; then git init; echo "Git initialized."; else echo "Git already initialized."; fi

deps:
	$(MIX) deps.get

compile:
	@LOG_FILE="/tmp/compile-manager-$$(date +%s).log"; \
	echo "Compiling manager and logging to $$LOG_FILE..."; \
	set -o pipefail; \
	$(MIX) compile 2>&1 | tee "$$LOG_FILE"; \
	rc=$$?; \
	echo "✓ Compilation log: $$LOG_FILE"; \
	exit $$rc

##@ Development commands
test: ## Run all tests
	$(MIX) test

credo: ## Run linter
	$(MIX) credo

dialyzer: deps ## Run static analysis
	$(MIX) dialyzer

DIALYZER_OUTPUT_FILE ?= /tmp/dialyzer_output.txt

dialyzer-debug: deps
	@echo "Running Dialyzer and saving output to: $(DIALYZER_OUTPUT_FILE)"; \
	set -o pipefail; \
	@$(MIX) dialyzer 2>&1 | tee $(DIALYZER_OUTPUT_FILE); \
	rc=$$?; \
	@echo ""; \
	@echo "✓ Dialyzer output saved to: $(DIALYZER_OUTPUT_FILE)"; \
	@echo "View with: cat $(DIALYZER_OUTPUT_FILE)"; \
	exit $$rc

coverage: ## Run tests with coverage
	$(MIX) coveralls

check: test credo dialyzer ## Run all checks (test, credo, dialyzer)
	@echo "All checks passed!"

format: ## Format Elixir code
	$(MIX) format

clean: ## Clean build artifacts
	$(MIX) clean
	rm -rf _build cover

##@ Release commands
release: check ## Build OTP release locally
	@echo "==============================================="
	@echo "Building OTP release"
	@echo "==============================================="
	rm -rf _build/prod/rel/outreach_manager_bot
	MIX_ENV=prod $(MIX) release
	@echo ""
	@echo "✓ Release built successfully"
	@echo "Location: _build/prod/rel/outreach_manager_bot/"
	@echo ""

publish-release: release ## Build, package, and publish to GitHub
	@if ! git rev-parse --git-dir > /dev/null 2>&1; then \
		echo "❌ Not a git repository"; \
		exit 1; \
	fi; \
	if ! git config --get remote.origin.url | grep -q "ergon-automation-labs"; then \
		echo "⚠️  Warning: Remote is not from ergon-automation-labs"; \
		echo "   Remote: $$(git config --get remote.origin.url)"; \
	fi
	@echo "==============================================="
	@echo "Publishing release to GitHub"
	@echo "==============================================="
	@echo ""
	@echo "Repo: $$(basename $$(pwd))"
	@echo "Branch: $$(git rev-parse --abbrev-ref HEAD)"
	@echo ""

	@set -e; \
	VERSION=$$(sed -n 's/^[[:space:]]*version:[[:space:]]*"\([^"]*\)".*/\1/p' mix.exs | head -n 1); \
	if [ -z "$$VERSION" ]; then \
		echo "Failed to resolve version from mix.exs"; \
		exit 1; \
	fi; \
	TARBALL="outreach_manager_bot-$$VERSION.tar.gz"; \
	echo "Version: $$VERSION"; \
	echo "Creating release tarball..."; \
	tar -czf "$$TARBALL" -C _build/prod/rel outreach_manager_bot/; \
	echo "✓ Tarball created: $$TARBALL"; \
	echo ""; \
	echo "Creating GitHub release v$$VERSION..."; \
	if gh release view "v$$VERSION" >/dev/null 2>&1; then \
		gh release upload "v$$VERSION" "$$TARBALL" --clobber; \
	else \
		gh release create "v$$VERSION" "$$TARBALL" \
			--title "Release v$$VERSION" \
			--notes "Outreach Manager Bot Elixir release v$$VERSION." \
			--draft=false; \
	fi

	@$(MAKE) publish-deploy-event TARGET=air
##@ Normal workflow
push-and-publish: ## Push then publish release asset
	@git push && $(MAKE) publish-release

##@ Operations (deployed server logs)
logs: ## Tail server log with grc (auto-detected by repo name; make -C .. install-grc)
	@$(SCRIPTS_DIRECTORY)/tail_bot_log.sh

# Deployment targets that delegate to monorepo
.PHONY: deploy-bot verify-bot verify-bot-nats bump-version

_FIND_MONOREPO_ROOT = \
	if [ -n "$(MONOREPO_ROOT)" ]; then \
		echo "$(MONOREPO_ROOT)"; \
		exit 0; \
	fi; \
	for CAND in ../../elixir_bots ../../../elixir_bots ../../../../elixir_bots; do \
		if [ -d "$$CAND/bot_army_infra" ] && grep -q "verify-bot-nats:" "$$CAND/Makefile" "$$CAND/make/deploy.mk" 2>/dev/null; then \
			echo "$$(cd "$$CAND" && pwd)"; \
			exit 0; \
		fi; \
	done; \
	CURRENT_DIR=$$(pwd); \
	while [ "$$CURRENT_DIR" != "/" ]; do \
		if [ -d "$$CURRENT_DIR/bots" ] || [ -d "$$CURRENT_DIR/bot_army_infra" ]; then \
			if grep -q "verify-bot-nats:" "$$CURRENT_DIR/Makefile" "$$CURRENT_DIR/make/deploy.mk" 2>/dev/null; then \
				echo "$$CURRENT_DIR"; \
				exit 0; \
			fi; \
		fi; \
		CURRENT_DIR=$$(dirname "$$CURRENT_DIR"); \
	done; \
	echo ""; \
	exit 1

deploy-bot:
	@MONOREPO_ROOT=$$($(call _FIND_MONOREPO_ROOT)) || { \
		echo "❌ Could not find monorepo root"; \
		echo "   Expected to find Makefile with 'deploy-bot' target"; \
		echo "   Current directory: $$(pwd)"; \
		exit 1; \
	}; \
	BOT_NAME=$$(basename $$(pwd) | sed 's/bot_army_//'); \
	echo "Deploying from: $$(pwd)"; \
	echo "Bot name: $$BOT_NAME"; \
	echo "Monorepo root: $$MONOREPO_ROOT"; \
	echo ""; \
	$(MAKE) -C "$$MONOREPO_ROOT" deploy-bot BOT=$$BOT_NAME

verify-bot:
	@MONOREPO_ROOT=$$($(call _FIND_MONOREPO_ROOT)) || { \
		echo "❌ Could not find monorepo root"; \
		exit 1; \
	}; \
	BOT_NAME=$$(basename $$(pwd) | sed 's/bot_army_//'); \
	$(MAKE) -C "$$MONOREPO_ROOT" verify-bot BOT=$$BOT_NAME

verify-bot-nats:
	@MONOREPO_ROOT=$$($(call _FIND_MONOREPO_ROOT)) || { \
		echo "❌ Could not find monorepo root"; \
		exit 1; \
	}; \
	BOT_NAME=$$(basename $$(pwd) | sed 's/bot_army_//'); \
	$(MAKE) -C "$$MONOREPO_ROOT" verify-bot-nats BOT=$$BOT_NAME

bump-version:
	@if [ -z "$(BUMP)" ]; then echo "Usage: make bump-version BUMP=major|minor|patch"; exit 1; fi
	@OLD=$$(grep 'version:' mix.exs | head -1 | sed -E 's/.*version: "([^"]+)".*/\1/'); \
	bash $(SCRIPTS_DIRECTORY)/bump_version.sh mix.exs $(BUMP) > /dev/null; \
	NEW=$$(grep 'version:' mix.exs | head -1 | sed -E 's/.*version: "([^"]+)".*/\1/'); \
	echo "✓ Bumped: $$OLD → $$NEW"

push: test compile credo ## Validate (test, compile, credo) then push
	@echo "✅ All validations passed"
	@echo "$$(date +%s)" > .push-validated
	@echo "✓ Proof-of-validation created"
	@$(MAKE) git-push


# Origin is the private git server; a `github` remote is kept so release
# publishing (gh) and the Jenkins poll still see every commit. The mirror is never
# fatal — the push that matters has already landed.
git-push: ## Push to origin, then mirror to the github remote if there is one
	@LOG="/tmp/git-push-$$(date +%s).log"; \
	if BOT_ARMY_PUSH=1 git push origin main > "$$LOG" 2>&1; then \
		tail -3 "$$LOG"; \
		if git remote get-url github >/dev/null 2>&1; then \
			BRANCH=$$(git rev-parse --abbrev-ref HEAD); \
			SHA=$$(git rev-parse HEAD); \
			if git ls-remote --exit-code --heads github "$$BRANCH" 2>/dev/null | grep -q "$$SHA"; then \
				echo "✓ github already has $$BRANCH at $$SHA"; \
			elif BOT_ARMY_PUSH=1 git push github "HEAD:$$BRANCH" >> "$$LOG" 2>&1; then \
				echo "✓ mirrored $$BRANCH to github"; \
			else \
				echo "⚠️  github mirror failed (origin has the work) — see $$LOG"; \
			fi; \
		fi; \
	else \
		cat "$$LOG"; echo "✗ Push failed — log: $$LOG"; exit 1; \
	fi
