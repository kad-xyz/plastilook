PROJECT    := StepLook.xcodeproj
SCHEME     := StepLook
BUILD_DIR  := build
BUILT_APP  := $(CURDIR)/$(BUILD_DIR)/Build/Products/Release/StepLook.app
DEBUG_APP  := $(CURDIR)/$(BUILD_DIR)/Build/Products/Debug/StepLook.app
APP        := /Applications/StepLook.app
PREVIEW_ID := local.steplook.app.preview
THUMB_ID   := local.steplook.app.thumbnail
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# A uv project that has CadQuery (OCP) installed; needed only by `make fixtures`.
FIXTURES_ENV ?= $(HOME)/Personal/gridfinity/generator
FIXTURES_DIR := $(CURDIR)/StepCore/Tests/StepCoreTests/Fixtures

.DEFAULT_GOAL := build
.PHONY: project test build install uninstall fixtures clean quit

project:
	@test -f Local.xcconfig || { \
		echo "error: Local.xcconfig is missing."; \
		echo "Run: cp Local.xcconfig.example Local.xcconfig, then put your team ID in it."; \
		exit 1; }
	xcodegen generate

test: project
	swift test --package-path StepCore
	xcodebuild test -project $(PROJECT) -scheme $(SCHEME) \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(BUILD_DIR)

build: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
		-derivedDataPath $(BUILD_DIR) build

# Quit a running StepLook and wait (up to 5 s) until it is gone.
quit:
	@pkill -x StepLook || true
	@for i in 1 2 3 4 5 6 7 8 9 10; do \
		pgrep -x StepLook >/dev/null || exit 0; sleep 0.5; \
	done; echo "error: StepLook is still running"; exit 1

# Without `-R -trusted` the extensions vanish from pluginkit after the app is replaced.
# This is enough to register them: the app does not have to be launched.
# Copies in the build folder are unregistered so that they do not shadow the installed one.
install: build
	@test -d "$(BUILT_APP)" || { echo "error: $(BUILT_APP) not found"; exit 1; }
	@$(MAKE) --no-print-directory quit
	rm -rf "$(APP)"
	ditto "$(BUILT_APP)" "$(APP)"
	-@"$(LSREGISTER)" -u "$(BUILT_APP)"
	@if [ -d "$(DEBUG_APP)" ]; then "$(LSREGISTER)" -u "$(DEBUG_APP)" || true; fi
	"$(LSREGISTER)" -f -R -trusted "$(APP)"
	qlmanage -r
	qlmanage -r cache
	@sleep 2
	pluginkit -m -i $(PREVIEW_ID)
	pluginkit -m -i $(THUMB_ID)

# `pluginkit -r` takes the paths of the extensions, not their identifiers.
uninstall: quit
	@for appex in "$(APP)"/Contents/PlugIns/*.appex "$(APP)"/Contents/Extensions/*.appex; do \
		if [ -d "$$appex" ]; then pluginkit -r "$$appex" || true; fi; \
	done
	-@"$(LSREGISTER)" -u "$(APP)"
	rm -rf "$(APP)"
	qlmanage -r

fixtures:
	cd "$(FIXTURES_ENV)" && uv run --no-sync python -I "$(CURDIR)/scripts/make-fixtures.py" "$(FIXTURES_DIR)"

clean:
	rm -rf $(BUILD_DIR) $(PROJECT)
