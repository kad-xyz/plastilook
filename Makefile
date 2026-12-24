PROJECT    := PlastiLook.xcodeproj
SCHEME     := PlastiLook
BUILD_DIR  := build
BUILT_APP  := $(CURDIR)/$(BUILD_DIR)/Build/Products/Release/PlastiLook.app
DEBUG_APP  := $(CURDIR)/$(BUILD_DIR)/Build/Products/Debug/PlastiLook.app
APP        := /Applications/PlastiLook.app
PREVIEW_ID := local.plastilook.app.preview
THUMB_ID   := local.plastilook.app.thumbnail
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# `make fixtures` also needs FIXTURES_ENV: the folder of a uv project with CadQuery installed.
FIXTURES_DIR := $(CURDIR)/Core/Tests/StepFormatTests/Fixtures

# Copies in the build folder shadow the installed app or outlive it.
UNREGISTER_BUILDS = for app in "$(BUILT_APP)" "$(DEBUG_APP)"; do \
		if [ -d "$$app" ]; then "$(LSREGISTER)" -u "$$app" || true; fi; \
	done

.DEFAULT_GOAL := build
.PHONY: project test build install uninstall fixtures clean quit

project:
	@test -f Local.xcconfig || { \
		echo "error: Local.xcconfig is missing."; \
		echo "Run: cp Local.xcconfig.example Local.xcconfig, then put your team ID in it."; \
		exit 1; }
	xcodegen generate

test: project
	swift test --package-path Core
	xcodebuild test -project $(PROJECT) -scheme $(SCHEME) \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(BUILD_DIR)

build: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
		-derivedDataPath $(BUILD_DIR) build

# Quit a running PlastiLook and wait (up to 5 s) until it is gone.
quit:
	@pkill -x PlastiLook || true
	@for i in 1 2 3 4 5 6 7 8 9 10; do \
		pgrep -x PlastiLook >/dev/null || exit 0; sleep 0.5; \
	done; echo "error: PlastiLook is still running"; exit 1

# Without `-R -trusted` the extensions vanish from pluginkit after the app is replaced.
# This is enough to register them: the app does not have to be launched.
install: build
	@test -d "$(BUILT_APP)" || { echo "error: $(BUILT_APP) not found"; exit 1; }
	@$(MAKE) --no-print-directory quit
	rm -rf "$(APP)"
	ditto "$(BUILT_APP)" "$(APP)"
	@$(UNREGISTER_BUILDS)
	"$(LSREGISTER)" -f -R -trusted "$(APP)"
	qlmanage -r
	qlmanage -r cache
	@sleep 2
	@for id in $(PREVIEW_ID) $(THUMB_ID); do \
		pluginkit -m -i "$$id" | grep -F "$$id" || { \
			echo "error: $$id is not registered, the extension will not work."; \
			echo "Run make install again."; \
			exit 1; }; \
	done

# `pluginkit -r` takes the paths of the extensions, not their identifiers.
uninstall: quit
	@for appex in "$(APP)"/Contents/PlugIns/*.appex "$(APP)"/Contents/Extensions/*.appex; do \
		if [ -d "$$appex" ]; then pluginkit -r "$$appex" || true; fi; \
	done
	@$(UNREGISTER_BUILDS)
	-@"$(LSREGISTER)" -u "$(APP)"
	rm -rf "$(APP)"
	qlmanage -r

fixtures:
	@test -n "$(FIXTURES_ENV)" || { \
		echo "error: FIXTURES_ENV is not set."; \
		echo "Run: make fixtures FIXTURES_ENV=/path/to/a/uv/project/with/cadquery"; \
		exit 1; }
	@test -d "$(FIXTURES_ENV)" || { echo "error: $(FIXTURES_ENV) not found"; exit 1; }
	cd "$(FIXTURES_ENV)" && uv run --no-sync python -I "$(CURDIR)/scripts/make-fixtures.py" "$(FIXTURES_DIR)"

clean:
	rm -rf $(BUILD_DIR) $(PROJECT)
