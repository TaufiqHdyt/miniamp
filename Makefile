.PHONY: bootstrap doctor project open build release-app release dmg install clean run test fixtures ctl bench app-bench library-bench

bootstrap: doctor
	brew bundle --file=Brewfile
	xcodegen generate --quiet

doctor:
	@xcodebuild -version >/dev/null 2>&1 \
	  && echo "Xcode: $$(xcodebuild -version | head -1)" \
	  || echo "Xcode: NOT ACTIVE. Install Xcode, then: sudo xcode-select -s /Applications/Xcode.app"
	@command -v brew >/dev/null || { echo "Homebrew missing: https://brew.sh"; exit 1; }
	@command -v xcodegen >/dev/null && echo "XcodeGen: $$(xcodegen --version)" || echo "XcodeGen: missing (make bootstrap)"

project:
	xcodegen generate --quiet

open: project
	open MiniAmp.xcodeproj

build: project
	xcodebuild -project MiniAmp.xcodeproj -scheme miniamp -configuration Debug -destination "platform=macOS,arch=$(shell uname -m)" -derivedDataPath build -quiet build

# ARCH=arm64 (default), x86_64 or universal.
ARCH ?= arm64
VERSION := $(shell awk '/MARKETING_VERSION:/ {print $$2; exit}' project.yml)
RELEASE_APP := build/Build/Products/Release/miniamp.app
RELEASE_ZIP := build/release/miniamp-$(VERSION)-$(ARCH).zip
RELEASE_DMG := build/release/miniamp-$(VERSION)-$(ARCH).dmg
APPLICATIONS_DIR ?= /Applications

# Separate derived data prevents an embedded service surviving a flag change.
.PHONY: discord-app discord-project
discord-project:
	xcodegen generate --quiet --spec project-discord.yml

discord-app: PROJECT_NAME := MiniAmpPresence
discord-app: BUILD_DIR := build/discord
discord-app: discord-project
release-app: PROJECT_NAME := MiniAmp
release-app: BUILD_DIR := build
release-app: project
release-app discord-app:
	@case "$(ARCH)" in arm64|x86_64|universal) ;; *) echo "ARCH must be arm64, x86_64 or universal"; exit 1;; esac
	xcodebuild -project $(PROJECT_NAME).xcodeproj -scheme miniamp -configuration Release -destination "generic/platform=macOS" \
	  -derivedDataPath $(BUILD_DIR) -quiet ONLY_ACTIVE_ARCH=NO ARCHS="$(if $(filter universal,$(ARCH)),arm64 x86_64,$(ARCH))" build
	codesign --verify --deep --strict "$(BUILD_DIR)/Build/Products/Release/miniamp.app"

# Creates the release ZIP and a local version tag if missing.
release: release-app
	@mkdir -p build/release
	ditto -c -k --keepParent "$(RELEASE_APP)" $(RELEASE_ZIP).tmp
	@mv -f $(RELEASE_ZIP).tmp $(RELEASE_ZIP)
	@git rev-parse -q --verify refs/tags/v$(VERSION) >/dev/null \
	  && echo "Tag v$(VERSION) exists; left as is" \
	  || { git tag -a v$(VERSION) -m "miniamp $(VERSION)" && echo "Tagged v$(VERSION) (local only)"; }
	@echo "$$(lipo -archs "$(RELEASE_APP)/Contents/MacOS/miniamp"): $(RELEASE_ZIP)"

dmg: release-app
	@mkdir -p build/release
	@set -e; \
	  staging=$$(mktemp -d build/release/dmg.XXXXXXXX); \
	  trap 'rm -rf "$$staging"' EXIT; \
	  ditto "$(RELEASE_APP)" "$$staging/miniamp.app"; \
	  ln -s /Applications "$$staging/Applications"; \
	  hdiutil create -ov -volname miniamp -srcfolder "$$staging" -format UDZO "$(RELEASE_DMG)"

INSTALL_BUILD := $(if $(filter 1,$(DISCORD)),build/discord,build)
install: $(if $(filter 1,$(DISCORD)),discord-app,release-app)
	@set -e; \
	  staging=$$(mktemp -d "$(APPLICATIONS_DIR)/.miniamp-install.XXXXXXXX"); \
	  trap 'rm -rf "$$staging"' EXIT; \
	  ditto "$(INSTALL_BUILD)/Build/Products/Release/miniamp.app" "$$staging/miniamp.app"; \
	  codesign --verify --deep --strict "$$staging/miniamp.app"; \
	  swift scripts/development/install-app.swift "$$staging/miniamp.app" "$(APPLICATIONS_DIR)/miniamp.app"; \
	  echo "Installed $(APPLICATIONS_DIR)/miniamp.app"

# Removes the app's build and the Kit's (both rebuild from scratch, vendored C/C++ included).
clean:
	rm -rf build Packages/MiniAmpKit/.build

test:
	swift test --package-path Packages/MiniAmpKit

fixtures:
	scripts/fixtures/make-fixtures.sh Fixtures 10

# Usage: make ctl ARGS="devices" | make ctl ARGS="play Fixtures/tone-96k-24.flac"
ctl:
	swift run --package-path Packages/MiniAmpKit -q miniampctl $(ARGS)

# Builds Debug, runs the app, and streams its trace logs here until it quits (Ctrl-C quits it).
# VERBOSE=1 adds system framework messages. Launch arguments go in ARGS,
# e.g. ARGS="-autoplay ~/Library/Containers/dev.miniamp.app/Data/tmp/tone-96k-24.flac"
run: build
	@VERBOSE=$(VERBOSE) scripts/development/run.sh $(ARGS)

bench:
	scripts/benchmarks/bench.sh $(or $(SECS),30)

# The app idle and playing, on a scratch library. CONFIG=Release for a Release build.
app-bench:
	scripts/benchmarks/app-bench.sh $(or $(SECS),30)

# Cold scan of a generated library, then a rescan with nothing changed. TRACKS=N (default 10000).
library-bench:
	swift build --package-path Packages/MiniAmpKit -c release --product miniampctl
	@set -e; \
	  scratch=$$(mktemp -d); \
	  trap 'rm -rf "$$scratch"' EXIT; \
	  scripts/fixtures/make-library.py "$(or $(TRACKS),10000)" "$$scratch/music"; \
	  ctl=Packages/MiniAmpKit/.build/release/miniampctl; \
	  "$$ctl" library scan "$$scratch/music" --db "$$scratch/library.sqlite"; \
	  "$$ctl" library scan "$$scratch/music" --db "$$scratch/library.sqlite"

.PHONY: check-artwork
check-artwork:
	mkdir -p build
	swiftc -swift-version 6 -module-cache-path build/ModuleCache -o build/check-artwork \
	  App/Sources/Integrations/NowPlayingArtwork.swift scripts/checks/check-now-playing-artwork.swift
	build/check-artwork

.PHONY: check-discord
check-discord:
	mkdir -p build
	swiftc -swift-version 6 -D DISCORD -module-cache-path build/ModuleCache -o build/check-discord \
	  App/Sources/Integrations/Discord/DiscordIPC.swift scripts/checks/check-discord.swift
	python3 scripts/checks/check-discord.py
