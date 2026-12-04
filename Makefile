.PHONY: all mac install-mac uninstall-mac ios install clean help

APP_NAME := MacRemote

# The default toolchain may be Command Line Tools, where `devicectl` does not
# exist. Point xcrun at a full Xcode when one is installed.
XCODE ?= /Applications/Xcode.app
ifeq ($(wildcard $(XCODE)),)
else
export DEVELOPER_DIR := $(XCODE)/Contents/Developer
endif
APP_BUNDLE := $(APP_NAME).app
INSTALL_DIR ?= /Applications
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

help:
	@echo "MacRemote"
	@echo ""
	@echo "  make                 build the macOS app"
	@echo "  make install-mac     build and install to $(INSTALL_DIR) (recommended)"
	@echo "  make uninstall-mac   remove the macOS app"
	@echo ""
	@echo "  make ios             build the iOS app (needs DEVICE=<udid>)"
	@echo "  make install         build and install the iOS app (needs DEVICE=<udid>)"
	@echo "  make clean           remove build output"
	@echo ""
	@echo "Find your device id with: xcrun devicectl list devices"

all: mac

# --- macOS -------------------------------------------------------------------

mac:
	@cd macos && ./build.sh

install-mac: mac
	@echo "→ installing to $(INSTALL_DIR)/$(APP_BUNDLE)"
	@rm -rf "$(INSTALL_DIR)/$(APP_BUNDLE)"
	@cp -R "macos/build/$(APP_BUNDLE)" "$(INSTALL_DIR)/"
	@$(LSREGISTER) -f "$(INSTALL_DIR)/$(APP_BUNDLE)"
	@echo "→ restarting"
	@pkill -f "$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)" 2>/dev/null || true
	@sleep 1
	@open "$(INSTALL_DIR)/$(APP_BUNDLE)"
	@echo "done — look for the phone icon in the menu bar"

uninstall-mac:
	@pkill -f "$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)" 2>/dev/null || true
	@rm -rf "$(INSTALL_DIR)/$(APP_BUNDLE)"
	@$(LSREGISTER) -u "$(INSTALL_DIR)/$(APP_BUNDLE)" 2>/dev/null || true
	@echo "removed $(INSTALL_DIR)/$(APP_BUNDLE)"

# --- iOS ---------------------------------------------------------------------

DEVICE ?=
TEAM ?=

# Team ID is not committed, so derive it from the local signing certificate.
# Override with TEAM=XXXXXXXXXX if you have several development certificates.
DETECT_TEAM = security find-certificate -c "Apple Development" -p 2>/dev/null \
	| openssl x509 -noout -subject 2>/dev/null \
	| sed -n 's/.*OU=\([A-Z0-9]*\).*/\1/p' | head -1

# Detection runs inside the recipe, not via $(shell): make's shell function
# behaves inconsistently with the exported DEVELOPER_DIR on GNU Make 3.81.
DETECT = xcrun devicectl list devices 2>/dev/null \
	| grep -E 'iPhone|iPad' | grep -v simulated | head -1 \
	| grep -oE '[0-9A-F]{8}-[0-9A-F]{16}'

ios:
	@dev="$(DEVICE)"; \
	if [ -z "$$dev" ]; then dev=$$($(DETECT)); fi; \
	if [ -z "$$dev" ]; then \
		echo "error: no paired iPhone found."; \
		echo "       plug it in, unlock it, then run: xcrun devicectl list devices"; \
		exit 1; \
	fi; \
	echo "→ device: $$dev"; \
	team="$(TEAM)"; \
	if [ -z "$$team" ]; then team=$$($(DETECT_TEAM)); fi; \
	if [ -z "$$team" ]; then \
		echo "error: no Apple Development certificate found."; \
		echo "       sign in to Xcode: Settings > Accounts"; \
		exit 1; \
	fi; \
	echo "→ team:   $$team"; \
	cd ios && xcodebuild -project iPhoneRemote.xcodeproj -scheme iPhoneRemote \
		-sdk iphoneos -configuration Release -destination "id=$$dev" \
		-derivedDataPath build -allowProvisioningUpdates \
		DEVELOPMENT_TEAM="$$team" build

install:
	@dev="$(DEVICE)"; \
	if [ -z "$$dev" ]; then dev=$$($(DETECT)); fi; \
	if [ -z "$$dev" ]; then \
		echo "error: no paired iPhone found."; \
		echo "       plug it in, unlock it, then run: xcrun devicectl list devices"; \
		exit 1; \
	fi; \
	$(MAKE) --no-print-directory ios DEVICE=$$dev || exit 1; \
	echo "→ installing"; \
	xcrun devicectl device install app --device $$dev \
		ios/build/Build/Products/Release-iphoneos/iPhoneRemote.app; \
	echo "→ launching"; \
	xcrun devicectl device process launch --device $$dev com.example.iphoneremote >/dev/null 2>&1 \
		|| echo "   unlock the phone and open iPhone Remote manually"; \
	echo "done"

clean:
	@rm -rf macos/build ios/build
