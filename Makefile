# Luna's front door: `make setup` once, `make doctor` whenever something looks off, `make help` for the rest.
# Each recipe speaks through scripts/setup/make-ui.sh: one row and its time a step, the output only when it fails.
# DEBUG=1 streams the full output of every step; `make help Q=<word>` lists only the targets that hold <word>.
SHELL := /bin/bash
.DEFAULT_GOAL := help
SETUP := scripts/setup
UI    := bash $(SETUP)/make-ui.sh

.PHONY: help setup doctor tools credentials integrations up down update dev logs \
	check test typecheck boundaries scripts-test plugin-test golden release-plan release-test

##@ Start here
help: ## [Q=<word>] This page, or only the targets that hold <word>
	@Q='$(Q)' $(UI) help $(MAKEFILE_LIST)

setup: ## Everything, step by step: tools, credentials, integrations, the machine, your repos
	@bash $(SETUP)/setup.sh

doctor: ## What this Mac has and lacks: tools, credentials, integrations, the machine, Laminar
	@bash $(SETUP)/doctor.sh

##@ Setup, one step at a time
tools: ## Install the tools Luna needs (Homebrew)
	@bash $(SETUP)/tools.sh

credentials: ## Engine credentials (Claude, Codex, OpenAI, Jev), the API token, GitHub
	@bash $(SETUP)/credentials.sh

integrations: ## Jira, the Slack inbox and machine settings, into .env
	@bash $(SETUP)/integrations.sh

##@ The machine
up: ## [LUNA_OBSERVE=off] Build the stage images, start Laminar, Postgres and the machine
	@$(UI) header "Up" "the stage images, Laminar, Postgres and the machine, in Docker"
	@pnpm start
	@$(UI) ok "The machine answers on http://127.0.0.1:4318 (its API docs at /docs)"

down: ## Stop the machine, Postgres and Laminar; their data and the credentials stay
	@$(UI) step "Stop the machine, Postgres and Laminar" pnpm stop

update: ## Take the newest commit of this branch (fast-forward only), then make up
	@bash $(SETUP)/update.sh

dev: ## Run the machine on this Mac with hot reload, on :4317 (Postgres stays in Docker)
	@$(UI) header "Dev" "the machine on this Mac, with hot reload"
	@pnpm dev

logs: ## Follow the machine's log in Docker
	@docker compose logs -f --tail=100 machine

##@ Checks
check: ## Every check a pull request runs: types, tests, build, layers, scripts, release tools
	@$(UI) header "Check" "what CI runs on a pull request"
	@$(UI) step "Postgres for the tests" pnpm db:up
	@$(UI) step "Types" pnpm turbo run typecheck
	@$(UI) step "Unit tests" pnpm turbo run test --concurrency=2
	@$(UI) step "Build" pnpm turbo run build
	@$(UI) step "Layer rules" pnpm boundaries
	@$(MAKE) --no-print-directory scripts-test release-test
	@$(UI) ok "Every check passed"

test: ## The unit tests of every package (starts Postgres first)
	@$(UI) step "Postgres for the tests" pnpm db:up
	@$(UI) step "Unit tests" pnpm turbo run test --concurrency=2

typecheck: ## tsc in every package
	@$(UI) step "Types" pnpm turbo run typecheck

boundaries: ## The layer and import rules (dependency-cruiser)
	@$(UI) step "Layer rules" pnpm boundaries

scripts-test: ## shellcheck the setup scripts, and their tests
	@$(UI) step "shellcheck" shellcheck -x -P SCRIPTDIR $(SETUP)/*.sh $(SETUP)/helpers/*.sh
	@$(UI) step "Setup script tests" bash $(SETUP)/lib.test.sh
	@$(UI) step "Update script tests" bash $(SETUP)/update.test.sh
	@$(UI) step "Make UI tests" bash $(SETUP)/make-ui.test.sh
	@$(UI) step "Start script tests" bash scripts/start.test.sh
	@$(UI) step "App script tests" node --test scripts/notch/coverage.test.mjs scripts/notch/lint-swift.test.mjs

plugin-test: ## The luna plugin: validate it, its mod tests, its Codex bridge tests
	@$(UI) step "Validate the plugin" claude plugin validate --strict tools/plugins/luna
	@$(UI) step "Validate the marketplace" claude plugin validate --strict .
	@$(UI) step "Mod tests" claude plugin test tools/plugins/luna
	@$(UI) step "Codex bridge tests" pnpm test:codex-hook

golden: ## One ticket through every gate, end to end (needs a running machine)
	@$(UI) header "Golden" "one ticket through every gate"
	@pnpm golden

##@ The app (Luna, the notch)
# Xcode builds it from apple/; XcodeGen writes the project from project.yml.
APPLE      := apple
SCHEME     ?= Luna
CONFIG     ?= Debug
BUILD_DIR  := $(CURDIR)/$(APPLE)/build
APP        := $(BUILD_DIR)/Build/Products/$(CONFIG)/Luna.app
INSTALL_TO ?= /Applications
LOG        := $(BUILD_DIR)/xcodebuild.log
TEST_LOG   := $(BUILD_DIR)/xcodebuild-test.log
XCODEBUILD := xcodebuild -project Luna.xcodeproj -scheme $(SCHEME) -configuration $(CONFIG) -derivedDataPath $(BUILD_DIR)

.PHONY: app-generate app-build app-warnings app-install app-run app-lint app-test app-test-ci app-test-ui app-test-process app-test-heavy app-test-serial app-test-snapshots app-coverage app-release-build app-quit app-uninstall app-clean

app-run: app-build app-quit ## [SCHEME= CONFIG=] Build Luna, then launch it from apple/build
	@$(UI) step "Launch Luna" open "$(APP)"

app-build: app-generate ## [SCHEME= CONFIG=] Build Luna.app into apple/build
	@mkdir -p $(BUILD_DIR)
	@$(UI) step "Build $(SCHEME) ($(CONFIG))" bash -c 'cd $(APPLE) && $(XCODEBUILD) build > "$(LOG)" 2>&1 \
		|| { grep -E "(: error: |^error: )" "$(LOG)" | sort -u; echo "the full log: $(LOG)"; exit 1; }'
	@$(UI) info "$$(grep -c 'warning:' $(LOG)) warning lines: make app-warnings lists them"

app-install: app-build app-quit ## [INSTALL_TO=] Build Luna, then put it in /Applications in place of the old copy
	@$(UI) step "Copy Luna.app into $(INSTALL_TO)" bash -c 'rm -rf "$(INSTALL_TO)/Luna.app" && cp -R "$(APP)" "$(INSTALL_TO)/Luna.app"'
	@$(UI) ok "Installed $(INSTALL_TO)/Luna.app"

# One run of a test plan (apple/TestPlans). Each plan runs the suites of one tag, or all but the
# tagged ones: LunaTests/Support/Tags.swift names the tags. $(1) names the step, $(2) is the plan,
# $(3) environment variables for xcodebuild, $(4) YES or NO for parallel testing: only the CI plan runs in parallel.
# A parallel run prints no "Test run with" line, so the count then comes from its passed test cases.
define APP_TEST
	@mkdir -p $(BUILD_DIR)
	@$(UI) step "$(1)" bash -c 'cd $(APPLE) && $(3) $(XCODEBUILD) test -testPlan $(2) -parallel-testing-enabled $(4) > "$(TEST_LOG)" 2>&1 \
		|| { grep -E "(recorded an issue|Test .* failed|: error: |^error: )" "$(TEST_LOG)" | head -60; echo "the full log: $(TEST_LOG)"; exit 1; }'
	@$(UI) info "$$(grep -E 'Test run with' $(TEST_LOG) | tail -1 | sed -E 's/^[^A-Za-z]*//')$$(grep -qE 'Test run with' $(TEST_LOG) || echo "$$(grep -c "^Test case .* passed" $(TEST_LOG)) test cases passed")"
endef

app-lint: ## The app's source rules that need no build: motion tokens, singletons, the island's window (scripts/notch/lint-swift.mjs)
	@$(UI) step "Swift source rules" node scripts/notch/lint-swift.mjs

app-test: app-generate ## Every Swift Testing suite of the app, one at a time (not the snapshots)
	$(call APP_TEST,App tests,All,,NO)

app-test-ci: app-generate ## What CI runs: every suite except the tagged ones, in parallel
	$(call APP_TEST,CI suites,Ci,,YES)

app-test-ui: app-generate ## The suites tagged .ui: windows, screens, hotkeys, the live app
	$(call APP_TEST,UI suites,Ui,,NO)

app-test-process: app-generate ## The suites tagged .process: real processes, sockets, real waits
	$(call APP_TEST,Process suites,Process,,NO)

app-test-heavy: app-generate ## The suites tagged .heavy
	$(call APP_TEST,Heavy suites,Heavy,,NO)

app-test-serial: app-generate ## The suites tagged .serial: shared singletons, one at a time
	$(call APP_TEST,Serial suites,Serial,,NO)

SNAPSHOT_DIR ?= $(BUILD_DIR)/snapshots
app-test-snapshots: app-generate ## [SNAPSHOT_DIR=] Draw every snapshot suite to PNG files (the LunaSnapshots target)
	@mkdir -p $(SNAPSHOT_DIR)
	$(call APP_TEST,Snapshots,Snapshots,TEST_RUNNER_LUNA_SNAPSHOT_DIR=$(SNAPSHOT_DIR),NO)
	@$(UI) info "PNG files in $(SNAPSHOT_DIR)"

# A new bundle name each run: xcodebuild refuses to write over a bundle that exists.
COVERAGE_BUNDLE = $(BUILD_DIR)/coverage-$(shell date +%Y%m%d-%H%M%S).xcresult
app-coverage: app-generate ## [MIN=] Line coverage of the app's Logic and API folders and of each Swift package; fails under a floor (scripts/notch/coverage-floors.json)
	@mkdir -p $(BUILD_DIR)
	@bundle="$(COVERAGE_BUNDLE)"; \
	$(UI) step "App tests with coverage" bash -c 'cd $(APPLE) && $(XCODEBUILD) test -testPlan All -parallel-testing-enabled NO -enableCodeCoverage YES -resultBundlePath "'"$$bundle"'" > "$(TEST_LOG)" 2>&1 \
		|| { grep -E "(recorded an issue|Test .* failed|: error: |^error: )" "$(TEST_LOG)" | head -60; echo "the full log: $(TEST_LOG)"; exit 1; }'; \
	node scripts/notch/coverage.mjs --xcresult "$$bundle" --packages --floors scripts/notch/coverage-floors.json $(if $(MIN),--min $(MIN))

app-warnings: ## The warnings of the last build, one line each
	@$(UI) header "Warnings" "of the last build ($(LOG))"
	@grep -E 'warning:' $(LOG) | grep -v 'Using the first of multiple' | sed -E 's#^$(CURDIR)/##' | sort -u

app-generate: ## Write Luna.xcodeproj from project.yml (after adding or moving a file)
	@$(UI) step "Write Luna.xcodeproj" bash -c 'cd $(APPLE) && xcodegen --quiet'

app-release-build: ## The Release configuration, unsigned (CI's scripts/notch/release.sh signs)
	@$(MAKE) --no-print-directory app-build CONFIG=Release

app-quit: ## Quit a running Luna, so the next launch is the new build
	@$(UI) step "Quit Luna" bash -c 'osascript -e "tell application \"Luna\" to quit" >/dev/null 2>&1; sleep 1'

app-uninstall: app-quit ## [INSTALL_TO=] Remove Luna.app from /Applications
	@$(UI) step "Remove $(INSTALL_TO)/Luna.app" rm -rf "$(INSTALL_TO)/Luna.app"

app-clean: ## Remove apple/build
	@$(UI) step "Remove apple/build" rm -rf $(BUILD_DIR)

##@ Release (the app)
release-plan: ## What the next beta would be, and the release build's steps; builds and publishes nothing
	@$(UI) header "Release plan" "nothing is built, signed or published"
	@pnpm release:dry-run -- --plan

release-test: ## The release tooling's tests: notes, feed, cut, the workflows' rules
	@$(UI) step "Release tooling tests" pnpm test:release
