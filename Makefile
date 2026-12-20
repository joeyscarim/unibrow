.PHONY: help debug release mac mac-install mac-check mac-check-servers mac-icon test test-servers

help: ## Show available commands
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{ printf "  make %-18s %s\n", $$1, $$2 }'

debug: ## Build, install, and launch a Debug build on your iPhone
	@scripts/install-device.sh

release: ## Build, install, and launch a Release build on your iPhone
	@scripts/install-device.sh --release

mac: ## Build the Mac app (Debug) and open it
	@scripts/mac.sh

mac-install: ## Build a Release Mac app, put it in /Applications, and open it
	@scripts/mac.sh --install

mac-check: ## Have the Mac app work its own windows against made-up machines
	@scripts/mac.sh --check

mac-check-servers: ## The same, and its terminal against a shell on an SSH server started on this Mac
	@scripts/mac.sh --check --servers

# The icons to choose from in the Mac app's Settings, besides the app's own.
# Each is one of the iPhone app's: add a name here, and a case in
# unibrowMacIcons/MacAppIcon.swift, to offer another.
MAC_ICON_CHOICES = Ember Violet Cyclops

mac-icon: ## Remake the Mac app's icons from the iPhone app's
	@swift scripts/mac-icon.swift unibrow/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png unibrowMac/Resources/Assets.xcassets/AppIcon.appiconset
	@for name in $(MAC_ICON_CHOICES); do \
		swift scripts/mac-icon.swift unibrow/Resources/Assets.xcassets/AppIcon-$$name.appiconset/AppIcon.png unibrowMacIcons/DockIcon-$$name.png || exit 1; \
	done

test: ## Run the tests of the code both apps share
	@scripts/test.sh

test-servers: ## The same, plus tests against a real SSH server started on this Mac
	@scripts/test.sh --servers
