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
	@$(UI) step "Make UI tests" bash $(SETUP)/make-ui.test.sh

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

.PHONY: app-generate app-build app-warnings app-install app-run app-test app-test-ci app-release-build app-quit app-uninstall app-clean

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

app-test: app-generate ## Every Swift Testing suite of the app
	@mkdir -p $(BUILD_DIR)
	@$(UI) step "App tests" bash -c 'cd $(APPLE) && $(XCODEBUILD) test > "$(TEST_LOG)" 2>&1 \
		|| { grep -E "(recorded an issue|Test .* failed|: error: |^error: )" "$(TEST_LOG)" | head -60; echo "the full log: $(TEST_LOG)"; exit 1; }'
	@$(UI) info "$$(grep -E 'Test run with' $(TEST_LOG) | tail -1 | sed -E 's/^[^A-Za-z]*//')"

# The suites CI runs on every pull request: the machine, the inbox, the board and their keys. They
# need no window, no account and no timing; a suite that measures (IdleCostTests) or draws stays local.
CI_SUITES := \
	MachineConnectionTests MachineConnectionLoopTests HarnessUnavailableTests ProjectAddTests MachineDomainsTests MachineDomainStoreTests MachineRegistryTests MachineCredentialsTests MachineSlackTests SlackKeysTests MachineSettingsTests MachineLifecycleTests MachineProcessRunnerTests \
	MachineOpsDomainTests OpsChartsTests FloorChartsTests FloorScoreboardTests ChartHoverTests RunningBoardTests MachineKeysTests RunLogModelTests MachineGitHubTests MachineWritesTests MachineReviewFixesTests GitMachineRulesTests GitMachineCardTests GitMachineViewsTests \
	SettingsPaneTests MachineAccountsTests MachineGitHubPicksTests GitUpdatedSinceReviewTests \
	GitHubReadsTests GitDeskTests GitPullDetailsTests MachinePullsTests PullKeysTests \
	InboxTests InboxDeckTests InboxNeedsTests InboxQueueTests InboxSlackTests InboxTeamsTests InboxCardKeysTests NotchInboxRowTests \
	GitInboxTests JiraInboxTests TeamsInboxTests TicketPartsTests \
	BoardLogicTests BoardStoreTests BoardVerbsTests BoardModelsTests BoardClocksTests BoardFiltersTests BoardLabelsTests BoardSavedViewsTests \
	BoardSettingsRulesTests BoardNavigatorFlagTests BoardPlannerTests \
	KeyStrokeTests KeyTableTests KeyChordTests KeyPromptTests PaletteCommandsTests KeyRouterTests KeyDeskTests WindowKeyRootTests \
	MachineJiraDomainTests JiraMachineTests JiraSurfaceTests JiraTabChoicesTests \
	MachineBoardMapTests MachineBoardChangesTests MachineBackingTests MachineReportsTests MachineBoardTests MachineRunsTests \
	TicketVerbsTests ReviewHunkTests ReviewWordsTests ReviewEditorTests TicketKeysTests TicketWorkspaceTests MachineBoardKeysTests MachineCardTests \
	MachineSessionToolsTests ProposalDeskTests SessionToolsScanTests StartWorkTests OutsideToolsTests \
	MachineInboxTests InboxMachineTests InboxMachineKeysTests GitHubActivityGuardTests \
	MachineGroupTests StorageWordsTests MachineGroupWordsTests ProjectKeysTests ProjectsWordsTests MachineBoardClientTests MachineLabelsProjectsTests MachineChatTicketsTests MachineRunControllerTests BoardCardStatesTests BoardPerformanceTests MachineStreamReplayTests TaskScreenTests TaskClickTests TaskPanelHeightTests

app-test-ci: app-generate ## The suites CI runs: the machine, the inbox, the board and their keys
	@$(UI) step "Every CI_SUITES name is a suite" bash -c 'for suite in $(CI_SUITES); do \
		grep -rqE "(struct|class) $$suite([^A-Za-z0-9]|$$)" $(APPLE)/LunaTests || { echo "No suite named $$suite (CI_SUITES)"; exit 1; }; done'
	@mkdir -p $(BUILD_DIR)
	@$(UI) step "CI suites" bash -c 'cd $(APPLE) && $(XCODEBUILD) test $(CI_SUITES:%=-only-testing:LunaTests/%) > "$(TEST_LOG)" 2>&1 \
		|| { grep -E "(recorded an issue|Test .* failed|: error: |^error: )" "$(TEST_LOG)" | head -60; echo "the full log: $(TEST_LOG)"; exit 1; }'
	@$(UI) info "$$(grep -E 'Test run with' $(TEST_LOG) | tail -1 | sed -E 's/^[^A-Za-z]*//')"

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
