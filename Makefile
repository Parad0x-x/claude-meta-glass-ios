# Claude Meta Glass iOS app. Run `make help` to list the targets.
# Needs macOS with Xcode 26.4 or later and XcodeGen (brew install xcodegen).

PROJECT    := ClaudeMetaGlass.xcodeproj
SCHEME     := ClaudeMetaGlass
KIT_DIR    := Packages/CMGKit
KIT_SCHEME := CMGKit-Package

# The simulator for tests. The default is the first available iPhone simulator.
# Override it, for example: make test DESTINATION='platform=iOS Simulator,name=iPhone 17'
# "?=" makes this lazy: the script runs only when a target uses DESTINATION.
DESTINATION ?= id=$(shell scripts/simulator-id.sh)

.DEFAULT_GOAL := help
.PHONY: help generate open build test test-kit clean

help: ## List the targets
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z_-]+:.*## / {printf "  %-9s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

generate: ## Generate the Xcode project from project.yml
	xcodegen generate

open: generate ## Generate the project and open it in Xcode
	open $(PROJECT)

build: generate ## Build the app for the simulator, without signing
	xcodebuild build -project $(PROJECT) -scheme $(SCHEME) -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO -quiet

# Signs locally, without a team: the camera tests need the Keychain, which refuses an unsigned app.
test: generate ## Run the unit tests through the app scheme, on an iPhone simulator
	xcodebuild test -project $(PROJECT) -scheme $(SCHEME) -destination '$(DESTINATION)' CODE_SIGN_IDENTITY=- -quiet

test-kit: ## Run the CMGKit unit tests from the package alone, on an iPhone simulator
	cd $(KIT_DIR) && xcodebuild test -scheme $(KIT_SCHEME) -destination '$(DESTINATION)' -quiet

clean: ## Remove the generated project and build output
	rm -rf $(PROJECT) DerivedData $(KIT_DIR)/.build
