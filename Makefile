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

# The DWG reader, a static library in Rust. `CARGO_TARGET_DIR` may come from outside; cargo runs in the
# folder of the crate, so a relative one is made absolute. The version of Rust is in rust-toolchain.toml:
# rustup's cargo uses it by itself, another cargo has to be of that version.
BRIDGE_DIR       := $(CURDIR)/Bridge/dwgbridge
BRIDGE_FRAMEWORK := $(CURDIR)/Core/Vendor/DwgBridge.xcframework
BRIDGE_SOURCES   := $(shell find Bridge/dwgbridge/src Bridge/dwgbridge/include -type f) \
	$(addprefix Bridge/dwgbridge/,Cargo.toml Cargo.lock rust-toolchain.toml)
BRIDGE_TARGET    := aarch64-apple-darwin
CARGO_TARGET_DIR ?= $(BRIDGE_DIR)/target
BRIDGE_BUILD     := $(if $(filter /%,$(CARGO_TARGET_DIR)),$(CARGO_TARGET_DIR),$(CURDIR)/$(CARGO_TARGET_DIR))
CARGO            ?= $(shell command -v cargo || echo "$(HOME)/.cargo/bin/cargo")
RUST_VERSION     := $(shell sed -n 's/^channel = "\(.*\)"/\1/p' Bridge/dwgbridge/rust-toolchain.toml)
RUN_CARGO         = cd "$(BRIDGE_DIR)" && CARGO_TARGET_DIR="$(BRIDGE_BUILD)" "$(CARGO)"
CHECK_CARGO       = @$(RUN_CARGO) --version 2>/dev/null | grep -qF "cargo $(RUST_VERSION) " || { \
		echo "error: Rust $(RUST_VERSION) is missing. Install rustup, see https://rustup.rs"; exit 1; }

# Copies in the build folder shadow the installed app or outlive it.
UNREGISTER_BUILDS = for app in "$(BUILT_APP)" "$(DEBUG_APP)"; do \
		if [ -d "$$app" ]; then "$(LSREGISTER)" -u "$$app" || true; fi; \
	done

.DEFAULT_GOAL := build
.PHONY: project bridge bridge-test test build install uninstall fixtures clean quit

project:
	@test -f Local.xcconfig || { \
		echo "error: Local.xcconfig is missing."; \
		echo "Run: cp Local.xcconfig.example Local.xcconfig, then put your team ID in it."; \
		exit 1; }
	xcodegen generate

bridge: $(BRIDGE_FRAMEWORK)/Info.plist

# `xcodebuild` writes Info.plist last and does not replace a framework that is there.
$(BRIDGE_FRAMEWORK)/Info.plist: $(BRIDGE_SOURCES)
	$(CHECK_CARGO)
	export MACOSX_DEPLOYMENT_TARGET=15.0; \
		$(RUN_CARGO) build --release --lib --locked --target $(BRIDGE_TARGET)
	rm -rf "$(BRIDGE_FRAMEWORK)"
	xcodebuild -create-xcframework \
		-library "$(BRIDGE_BUILD)/$(BRIDGE_TARGET)/release/libdwgbridge.a" \
		-headers "$(BRIDGE_DIR)/include" -output "$(BRIDGE_FRAMEWORK)"

# With the same target as `bridge`, cargo uses the libraries built there.
bridge-test:
	$(CHECK_CARGO)
	export MACOSX_DEPLOYMENT_TARGET=15.0; \
		$(RUN_CARGO) test --release --locked --target $(BRIDGE_TARGET)

test: project bridge bridge-test
	swift test --package-path Core
	xcodebuild test -project $(PROJECT) -scheme $(SCHEME) \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(BUILD_DIR)

build: project bridge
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
