.PHONY: help debug release

help: ## Show available commands
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{ printf "  make %-10s %s\n", $$1, $$2 }'

debug: ## Build, install, and launch a Debug build on your iPhone
	@scripts/install-device.sh

release: ## Build, install, and launch a Release build on your iPhone
	@scripts/install-device.sh --release
