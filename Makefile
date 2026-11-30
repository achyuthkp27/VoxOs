# Recipes run under bash with pipefail so a failing command in a pipeline fails the
# target. Without it `xcodebuild test | grep ... | sort` reported the exit status of
# `sort`, and `make test` could never fail.
SHELL := /bin/bash
.SHELLFLAGS := -o pipefail -c

# Define a directory for dependencies in the user's home folder
DEPS_DIR := $(HOME)/VoxOS-Dependencies
WHISPER_CPP_DIR := $(DEPS_DIR)/whisper.cpp
# Pinned so every machine builds the same whisper.xcframework. Previously this
# tracked master, so a fresh clone got whatever upstream happened to be that day.
# This is the commit local builds were already on; bump it deliberately.
WHISPER_CPP_REF ?= c4ac0012a8f5a2082dfca6aad4ddfd8b2c02b337
FRAMEWORK_PATH := $(WHISPER_CPP_DIR)/build-apple/whisper.xcframework
LOCAL_DERIVED_DATA := $(CURDIR)/.local-build
# Swift package checkouts for `make local`, kept outside LOCAL_DERIVED_DATA: that folder is wiped
# on every build, which re-cloned every package (mlx-swift, swift-syntax, …) each time.
LOCAL_PACKAGES := $(CURDIR)/.local-packages
# Debug (default) builds fast and is unoptimised; `make local LOCAL_CONFIG=Release` builds the optimised app.
LOCAL_CONFIG ?= Debug
TEST_DERIVED_DATA := $(CURDIR)/.local-build-tests
# Xcode registers every app it builds with Launch Services, and Spotlight lists registered apps:
# a build product left registered shows as a second "VoxOS" beside the installed one.
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Unregisters and deletes the test run's app bundles. Run when a test run ends, and again when one
# starts, for a run that was interrupted before it could. The host has its own bundle id but the
# app's name and icon, so any copy left on disk can come back in Spotlight as a second "VoxOS"
# (Spotlight kept listing it after it was unregistered); the next run rebuilds the bundles.
UNREGISTER_TEST_APPS = for app in $(TEST_DERIVED_DATA)/Build/Products/*/*.app; do \
	[ -d "$$app" ] && { "$(LSREGISTER)" -u "$$app" >/dev/null 2>&1; rm -rf "$$app"; }; done; true
# The test host is the app itself. Sharing the app's bundle identifier let macOS resolve
# the login item to whichever copy ran last, so a test run re-pointed it at this throwaway
# build and the next login tried to start a bundle that cannot load whisper.framework.
TEST_BUNDLE_ID_SUFFIX := .testhost
TEST_RESULT_BUNDLE := $(TEST_DERIVED_DATA)/TestResults/latest.xcresult
LOCAL_CODESIGN_IDENTITY ?=
# `make local` installs straight to /Applications so no stray copies are left
# lying around in ~/Downloads for Spotlight to index.
INSTALL_PATH ?= /Applications/VoxOS.app

.PHONY: parakeet-redux all clean whisper setup build local check healthcheck help dev run release release-setup test snapshots lint format hooks

# Default target
all: check build

# Development workflow
dev: local run

# Prerequisites
check:
	@echo "Checking prerequisites..."
	@command -v git >/dev/null 2>&1 || { echo "git is not installed"; exit 1; }
	@command -v xcodebuild >/dev/null 2>&1 || { echo "xcodebuild is not installed (need Xcode)"; exit 1; }
	@command -v swift >/dev/null 2>&1 || { echo "swift is not installed"; exit 1; }
	@echo "Prerequisites OK"

healthcheck: check

# Build process
whisper:
	@mkdir -p $(DEPS_DIR)
	@if [ ! -d "$(FRAMEWORK_PATH)" ]; then \
		echo "Building whisper.xcframework in $(DEPS_DIR)..."; \
		if [ ! -d "$(WHISPER_CPP_DIR)" ]; then \
			git clone https://github.com/ggerganov/whisper.cpp.git $(WHISPER_CPP_DIR); \
		fi; \
		(cd $(WHISPER_CPP_DIR) && git fetch --tags origin && git checkout --quiet $(WHISPER_CPP_REF)); \
		cd $(WHISPER_CPP_DIR) && ./build-xcframework.sh; \
	else \
		echo "whisper.xcframework already built in $(DEPS_DIR), skipping build"; \
	fi

setup: whisper
	@echo "Whisper framework is ready at $(FRAMEWORK_PATH)"
	@echo "Please ensure your Xcode project references the framework from this new location."

build: setup
	xcodebuild -project VoxOS.xcodeproj -scheme VoxOS -configuration Debug CODE_SIGN_IDENTITY="" build

# Build locally with stable Apple Development signing when available.
local: check setup
	@echo "Building VoxOS for local use (no Apple Developer certificate required)..."
	@rm -rf "$(LOCAL_DERIVED_DATA)"
	@mkdir -p "$(LOCAL_DERIVED_DATA)" && touch "$(LOCAL_DERIVED_DATA)/.metadata_never_index"
	@SIGNING_IDENTITY="$(LOCAL_CODESIGN_IDENTITY)"; \
	if [ -z "$$SIGNING_IDENTITY" ]; then \
		SIGNING_IDENTITIES=$$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development: / { print $$2 }'); \
		SIGNING_IDENTITY_COUNT=$$(printf '%s\n' "$$SIGNING_IDENTITIES" | awk 'NF { count++ } END { print count + 0 }'); \
		if [ "$$SIGNING_IDENTITY_COUNT" -eq 1 ]; then \
			SIGNING_IDENTITY=$$(printf '%s\n' "$$SIGNING_IDENTITIES" | awk 'NF { print; exit }'); \
		elif [ "$$SIGNING_IDENTITY_COUNT" -gt 1 ]; then \
			echo "Multiple Apple Development identities found; set LOCAL_CODESIGN_IDENTITY to choose one; using ad-hoc signing"; \
		fi; \
	fi; \
	if [ -n "$$SIGNING_IDENTITY" ] && [ "$$SIGNING_IDENTITY" != "-" ]; then \
		SIGNING_REQUIRED=YES; \
		echo "Using stable local signing identity: $$SIGNING_IDENTITY"; \
	else \
		SIGNING_IDENTITY="-"; \
		SIGNING_REQUIRED=NO; \
		echo "Using ad-hoc signing (permissions may need approval after rebuilds)"; \
	fi; \
	xcodebuild -project VoxOS.xcodeproj -scheme VoxOS -configuration $(LOCAL_CONFIG) \
		-derivedDataPath "$(LOCAL_DERIVED_DATA)" \
		-clonedSourcePackagesDirPath "$(LOCAL_PACKAGES)" \
		-xcconfig LocalBuild.xcconfig \
		-skipPackagePluginValidation \
		-skipMacroValidation \
		LOCAL_CODE_SIGN_IDENTITY="$$SIGNING_IDENTITY" \
		CODE_SIGNING_REQUIRED="$$SIGNING_REQUIRED" \
		CODE_SIGNING_ALLOWED=YES \
		DEVELOPMENT_TEAM="" \
		CODE_SIGN_ENTITLEMENTS="$(CURDIR)/VoxOS/VoxOS.local.entitlements" \
		SWIFT_ACTIVE_COMPILATION_CONDITIONS='$$(inherited) LOCAL_BUILD' \
		build
	@# The build product leaves Launch Services before anything asks for VoxOS, and the running
	@# app is quit by its installed path: a request by name could resolve to the build product,
	@# which then counts as used and shows in Spotlight as a second VoxOS.
	@APP_PATH="$(LOCAL_DERIVED_DATA)/Build/Products/$(LOCAL_CONFIG)/VoxOS.app" && \
	if [ -d "$$APP_PATH" ]; then \
		"$(LSREGISTER)" -u "$$APP_PATH" >/dev/null 2>&1 || true; \
		if pgrep -x VoxOS >/dev/null; then \
			echo "Quitting running VoxOS..."; \
			osascript -e 'tell application "$(INSTALL_PATH)" to quit' >/dev/null 2>&1 || true; \
			for i in $$(seq 1 20); do \
				pgrep -x VoxOS >/dev/null || break; \
				sleep 0.5; \
			done; \
			if pgrep -x VoxOS >/dev/null; then \
				echo "VoxOS did not quit in 10s; terminating it before replacing the bundle"; \
				pkill -x VoxOS || true; \
				for i in $$(seq 1 10); do \
					pgrep -x VoxOS >/dev/null || break; \
					sleep 0.5; \
				done; \
				pkill -9 -x VoxOS 2>/dev/null || true; \
				sleep 1; \
			fi; \
		fi; \
		echo "Installing to $(INSTALL_PATH)..."; \
		rm -rf "$(INSTALL_PATH)"; \
		ditto "$$APP_PATH" "$(INSTALL_PATH)"; \
		xattr -cr "$(INSTALL_PATH)"; \
		"$(LSREGISTER)" -u "$$APP_PATH" >/dev/null 2>&1 || true; \
		echo ""; \
		echo "Build complete! Installed to: $(INSTALL_PATH)"; \
		echo "Run with: make run"; \
		echo ""; \
		echo "Limitations of local builds:"; \
		echo "  - No iCloud dictionary sync"; \
		echo "  - No automatic updates (pull new code and rebuild to update)"; \
	else \
		echo "Error: Could not find built VoxOS.app at $$APP_PATH"; \
		exit 1; \
	fi

# Run application
run:
	@if [ -d "$(INSTALL_PATH)" ]; then \
		echo "Opening $(INSTALL_PATH)..."; \
		open "$(INSTALL_PATH)"; \
	else \
		echo "VoxOS is not installed. Run 'make local' first."; \
		exit 1; \
	fi

# Build a signed, notarized DMG and matching local Sparkle Appcast.
release: whisper
	@if [ -n "$(NOTES)" ]; then \
		./scripts/release.sh --notes "$(NOTES)" $(RELEASE_ARGS); \
	else \
		./scripts/release.sh $(RELEASE_ARGS); \
	fi

# Store Apple's notarization credentials securely in Keychain.
release-setup:
	@./scripts/setup-release-notarization.sh

# Cleanup
clean:
	@echo "Cleaning build artifacts..."
	@rm -rf $(DEPS_DIR)
	@echo "Clean complete"
	@rm -rf "$(TEST_DERIVED_DATA)"

# Help
help:
	@echo "Available targets:"
	@echo "  check/healthcheck  Check if required CLI tools are installed"
	@echo "  whisper            Clone and build whisper.cpp XCFramework"
	@echo "  parakeet-redux     Run the local Parakeet Redux transcription server"
	@echo "  setup              Copy whisper XCFramework to VoxOS project"
	@echo "  build              Build the VoxOS Xcode project"
	@echo "  local              Build, sign with your Apple Development identity, install to /Applications"
	@echo "    LOCAL_CONFIG=Release builds the optimised app (slower to build, faster to run)"
	@echo "    LOCAL_CODESIGN_IDENTITY=<SHA or name> overrides automatic Apple Development detection"
	@echo "  run                Launch the installed VoxOS app"
	@echo "  test               Run the unit tests"
	@echo "  snapshots          Draw the reference images again, after a change to how something should look"
	@echo "  lint               Check formatting with swift-format"
	@echo "  format             Reformat sources in place with swift-format"
	@echo "  hooks              Run lint before every git push"
	@echo "  dev                Build and run the app (for development)"
	@echo "  release            Build DMG and Appcast using release-notes/<version>.html"
	@echo "  release-setup      Store notarization credentials in Keychain"
	@echo "  all                Run full build process (default)"
	@echo "  clean              Remove build artifacts"
	@echo "  help               Show this help message"

# Unit tests. Uses its own derived data so it never disturbs `make local`.
# The full xcodebuild log lands in $(TEST_DERIVED_DATA)/test.log; the console shows
# build errors and test failures, and the run is scored from the .xcresult bundle
# (the console stream omits most swift-testing cases).
# What `make test` runs: everything, or one suite (TEST_ONLY=VoxOSTests/NotchSnapshotTests).
TEST_ONLY ?= VoxOSTests

# Draws the snapshot tests' reference images again. Look at each changed image before committing it.
snapshots:
	@TEST_RUNNER_VOXOS_RECORD_SNAPSHOTS=1 $(MAKE) test TEST_ONLY=VoxOSTests/NotchSnapshotTests
	@git status --short VoxOSTests/Snapshots

test: check
	@$(UNREGISTER_TEST_APPS)
	@mkdir -p $(TEST_DERIVED_DATA) && touch $(TEST_DERIVED_DATA)/.metadata_never_index
	@# Removed so a build failure cannot be scored against the previous green run.
	@# Only this explicit bundle is cleared — deleting Xcode's own Logs/Test store
	@# breaks the log importer and produces an unreadable result bundle.
	@rm -rf $(TEST_RESULT_BUNDLE)
	@mkdir -p $(dir $(TEST_RESULT_BUNDLE))
	@trap '$(UNREGISTER_TEST_APPS); exit 130' INT TERM; \
	SIGNING_IDENTITY=$$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development: / { print $$2; exit }'); \
	xcodebuild test -project VoxOS.xcodeproj -scheme VoxOS -destination 'platform=macOS' \
		-derivedDataPath $(TEST_DERIVED_DATA) -xcconfig LocalBuild.xcconfig \
		-resultBundlePath $(TEST_RESULT_BUNDLE) \
		-skipPackagePluginValidation -skipMacroValidation -only-testing:$(TEST_ONLY) \
		LOCAL_CODE_SIGN_IDENTITY="$${SIGNING_IDENTITY:--}" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM="" \
		CODE_SIGN_ENTITLEMENTS="$(CURDIR)/VoxOS/VoxOS.local.entitlements" \
		SWIFT_ACTIVE_COMPILATION_CONDITIONS='$$(inherited) LOCAL_BUILD' ENABLE_TESTABILITY=YES \
		VOXOS_BUNDLE_ID_SUFFIX=$(TEST_BUNDLE_ID_SUFFIX) \
		> $(TEST_DERIVED_DATA)/test.log 2>&1; \
	STATUS=$$?; \
	grep -E "[0-9]+: error:|^error:|✘|recorded an issue|Test run|TEST (SUCCEEDED|FAILED)" $(TEST_DERIVED_DATA)/test.log || true; \
	if [ $$STATUS -ne 0 ] && [ ! -d $(TEST_RESULT_BUNDLE) ]; then \
		echo "xcodebuild failed before running any test — see $(TEST_DERIVED_DATA)/test.log"; \
		tccutil reset All com.achyuthkp.VoxOS$(TEST_BUNDLE_ID_SUFFIX) >/dev/null 2>&1 || true; \
		exit $$STATUS; \
	fi
	@# The test host is a second app to macOS. Whatever it registers in Privacy settings while hosting
	@# tests is cleared here, so it never leaves a stale "VoxOS" row or re-prompts on the next run.
	@# test-summary.sh exits 1 when a test fails, so the reset runs after it in the same shell and
	@# the summary's exit code is returned last; a failing run still fails `make test`.
	@./scripts/test-summary.sh $(TEST_RESULT_BUNDLE); \
	STATUS=$$?; \
	tccutil reset All com.achyuthkp.VoxOS$(TEST_BUNDLE_ID_SUFFIX) >/dev/null 2>&1 || true; \
	$(UNREGISTER_TEST_APPS); \
	exit $$STATUS

# Formatting, configured by .swift-format. swift-format ships inside the Xcode
# toolchain rather than on PATH, hence `xcrun`.
# AlwaysUseLowerCamelCase and ReplaceForEachWithForLoop are off: the first cannot tell
# a Codable property whose name is a wire-format JSON key from a badly named constant, and the second is a style opinion with no behaviour change.
SWIFT_FORMAT_PATHS := VoxOS Shared VoxOSTests VoxOSRefineXPC Packages

lint:
	@xcrun swift-format lint --strict --recursive --parallel $(SWIFT_FORMAT_PATHS)

format:
	@xcrun swift-format format --in-place --recursive --parallel $(SWIFT_FORMAT_PATHS)

# Points git at scripts/git-hooks, whose pre-push hook runs `make lint`.
hooks:
	@git config core.hooksPath scripts/git-hooks
	@echo "Git hooks on: lint runs before every push (skip once with git push --no-verify)."

# Local Parakeet Redux transcription server (see scripts/parakeet-redux/README.md)
parakeet-redux:
	@scripts/parakeet-redux/run.sh
