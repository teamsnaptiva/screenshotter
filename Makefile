# Screenshotter developer tasks. Run `make help` for a list.

PROJECT      := Screenshotter.xcodeproj
SCHEME       := Screenshotter
PACKAGE_DIR  := Packages/ScreenshotterKit
DERIVED_DATA := build/DerivedData
CONFIG       ?= Debug
APP          := $(DERIVED_DATA)/Build/Products/$(CONFIG)/Screenshotter.app
XCODEBUILD   := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration $(CONFIG) -derivedDataPath $(DERIVED_DATA) -destination 'platform=macOS'

.PHONY: help bootstrap project build test lint format run clean release ci

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

bootstrap: ## Install tools, configure local signing and generate the Xcode project
	@Scripts/bootstrap.sh
	@$(MAKE) project

project: ## Generate Screenshotter.xcodeproj from project.yml
	@xcodegen generate --quiet

build: project ## Build the app
	@$(XCODEBUILD) build | xcbeautify 2>/dev/null || $(XCODEBUILD) build -quiet

test: ## Run all unit and snapshot tests
	@cd $(PACKAGE_DIR) && swift test --parallel

lint: ## Check formatting with swift-format
	@swift format lint --strict --recursive --parallel App/Sources $(PACKAGE_DIR)/Sources $(PACKAGE_DIR)/Tests $(PACKAGE_DIR)/Package.swift

ci: ## Run every CI check locally: lint, localizations, tests and an unsigned Release build
	@$(MAKE) lint
	@python3 Scripts/l10n.py --check
	@$(MAKE) test
	@$(MAKE) project
	@xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release -derivedDataPath $(DERIVED_DATA) \
		-destination 'platform=macOS' CODE_SIGN_IDENTITY=- build -quiet
	@git checkout -- $(PACKAGE_DIR)/Package.resolved 2>/dev/null || true
	@echo "All CI checks passed."

format: ## Format sources in place
	@swift format format --in-place --recursive --parallel App/Sources $(PACKAGE_DIR)/Sources $(PACKAGE_DIR)/Tests $(PACKAGE_DIR)/Package.swift

run: build ## Build and launch the app
	@pkill -x Screenshotter 2>/dev/null || true
	@open "$(APP)"

clean: ## Remove build products
	@rm -rf build $(PACKAGE_DIR)/.build $(PROJECT)

release: ## Build, sign, notarize and package a release (see Scripts/release.sh)
	@Scripts/release.sh
