# Luna's front door: `make setup` once, `make doctor` whenever something looks off.
# Every target is a script under scripts/setup/ (or a pnpm script), safe to run again; the app-* targets drive Xcode for apple/.
SHELL := /bin/bash
.DEFAULT_GOAL := help
SETUP := scripts/setup

.PHONY: help setup doctor tools credentials integrations up down update board

help: ## Show these targets
	@bash -c 'source $(SETUP)/helpers/banner.sh && banner_show "make <target>"'
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN { FS = ":.*## " } { printf "  \033[1;36m%-18s\033[0m %s\n", $$1, $$2 }'
	@echo
	@echo "  app-*: SCHEME=Luna|LunaAppStore  CONFIG=Debug|Release  INSTALL_TO=/Applications"

setup: ## Everything, step by step: tools, credentials, integrations, the machine, the board, your repos
	@bash $(SETUP)/setup.sh

doctor: ## Check tools, credentials, integrations, the running machine, Laminar and whether runs are traced
	@bash $(SETUP)/doctor.sh

tools: ## Install the tools Luna needs (Homebrew)
	@bash $(SETUP)/tools.sh

credentials: ## Engine credentials (Claude, Codex, OpenAI, Jev), the API token, GitHub
	@bash $(SETUP)/credentials.sh

integrations: ## Jira, the Slack inbox and machine settings, into .env
	@bash $(SETUP)/integrations.sh

up: ## Build the stage images, start Laminar (~2 GB of images and RAM, restarts with Docker, LUNA_OBSERVE=off skips it), Postgres and the machine (pnpm start)
	@pnpm start

down: ## Stop the machine, Postgres and Laminar, keeping their data and the credentials
	@pnpm stop

update: ## Take the newest version of this branch (fast-forward only), then make up
	@bash $(SETUP)/update.sh

board: ## Build the board and link it into herdr
	@pnpm board:link

# The macOS app, Luna (the notch). Xcode builds it from apple/; XcodeGen writes the project from project.yml.
APPLE      := apple
SCHEME     ?= Luna
CONFIG     ?= Debug
BUILD_DIR  := $(CURDIR)/$(APPLE)/build
APP        := $(BUILD_DIR)/Build/Products/$(CONFIG)/Luna.app
INSTALL_TO ?= /Applications
LOG        := $(BUILD_DIR)/xcodebuild.log
XCODEBUILD := xcodebuild -project Luna.xcodeproj -scheme $(SCHEME) -configuration $(CONFIG) -derivedDataPath $(BUILD_DIR)

.PHONY: app-generate app-build app-warnings app-install app-run app-test app-test-ci app-release-build app-quit app-uninstall app-clean

app-generate: ## App: write Luna.xcodeproj from project.yml (run after adding or moving a file)
	@cd $(APPLE) && xcodegen --quiet

# Xcode's whole transcript goes to LOG; the terminal gets a result line, and the errors if it failed.
app-build: app-generate ## App: build Luna.app into apple/build (full log in apple/build/xcodebuild.log)
	@mkdir -p $(BUILD_DIR)
	@echo "Building $(SCHEME) ($(CONFIG))…"
	@cd $(APPLE) && $(XCODEBUILD) build > $(LOG) 2>&1 \
		|| { grep -E 'error:' $(LOG) | sort -u; echo "Build failed. Full log: $(LOG)"; exit 1; }
	@echo "Build succeeded, $$(grep -c 'warning:' $(LOG)) warning lines (make app-warnings to list them)."

app-warnings: ## App: list the warnings from the last build
	@grep -E 'warning:' $(LOG) | grep -v 'Using the first of multiple' | sed -E 's#^$(CURDIR)/##' | sort -u

app-install: app-build app-quit ## App: build, then copy Luna.app into /Applications (replaces the old copy)
	@bash -c 'source $(SETUP)/helpers/banner.sh && banner_show "installed"'
	rm -rf "$(INSTALL_TO)/Luna.app"
	cp -R "$(APP)" "$(INSTALL_TO)/Luna.app"
	@echo "Installed $(INSTALL_TO)/Luna.app"

app-run: app-build app-quit ## App: build and launch Luna from apple/build
	@bash -c 'source $(SETUP)/helpers/banner.sh && banner_show "launching"'
	open "$(APP)"

app-test: app-generate ## App: run the Swift Testing suites
	cd $(APPLE) && $(XCODEBUILD) test

# The suites CI runs on every pull request: the machine, the inbox, the board and their keys. They
# need no window, no account and no timing; a suite that measures (IdleCostTests) or draws stays local.
CI_SUITES := \
	MachineConnectionTests MachineConnectionLoopTests HarnessUnavailableTests ProjectAddTests MachineDomainsTests MachineDomainStoreTests MachineRegistryTests MachineCredentialsTests MachineSlackTests SlackKeysTests MachineSettingsTests MachineLifecycleTests MachineProcessRunnerTests \
	MachineOpsDomainTests OpsChartsTests FloorChartsTests RunningBoardTests MachineKeysTests RunLogModelTests MachineGitHubTests MachineWritesTests MachineReviewFixesTests GitMachineRulesTests GitMachineCardTests GitMachineViewsTests \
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

app-test-ci: app-generate ## App: run the suites CI runs (machine, inbox, board, keys)
	@for suite in $(CI_SUITES); do grep -rqE "(struct|class) $$suite([^A-Za-z0-9]|$$)" $(APPLE)/LunaTests \
		|| { echo "No suite named $$suite (CI_SUITES)"; exit 1; }; done
	cd $(APPLE) && $(XCODEBUILD) test $(CI_SUITES:%=-only-testing:LunaTests/%)

app-release-build: ## App: build the Release configuration (unsigned local build; CI's release.sh signs)
	$(MAKE) app-build CONFIG=Release

app-quit: ## App: quit a running Luna so the next launch is the new build
	-@osascript -e 'tell application "Luna" to quit' >/dev/null 2>&1; sleep 1

app-uninstall: app-quit ## App: remove Luna.app from /Applications
	rm -rf "$(INSTALL_TO)/Luna.app"

app-clean: ## App: remove apple/build
	rm -rf $(BUILD_DIR)
