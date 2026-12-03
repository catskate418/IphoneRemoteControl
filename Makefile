.PHONY: all mac ios clean help

help:
	@echo "MacRemote"
	@echo ""
	@echo "  make mac     build the macOS menu bar app"
	@echo "  make ios     build the iOS app (needs DEVICE=<udid>)"
	@echo "  make install install the iOS app on DEVICE=<udid>"
	@echo "  make clean   remove build output"
	@echo ""
	@echo "Find your device id with: xcrun devicectl list devices"

all: mac

mac:
	@cd macos && ./build.sh

DEVICE ?=
ios:
	@if [ -z "$(DEVICE)" ]; then echo "set DEVICE=<udid>"; exit 1; fi
	@cd ios && xcodebuild -project iPhoneRemote.xcodeproj -scheme iPhoneRemote \
		-sdk iphoneos -configuration Release -destination 'id=$(DEVICE)' \
		-derivedDataPath build -allowProvisioningUpdates build

install: ios
	@if [ -z "$(DEVICE)" ]; then echo "set DEVICE=<udid>"; exit 1; fi
	@xcrun devicectl device install app --device $(DEVICE) \
		ios/build/Build/Products/Release-iphoneos/iPhoneRemote.app

clean:
	@rm -rf macos/build ios/build
