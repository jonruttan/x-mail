# Install copies two bundles: mail-client to <share>/bundles/mail-client and
# mail-server to <share>/bundles/mail-server, where `x -l NAME` finds each: a
# bundle is installed when its files are there.  The root bundle.xon is
# mail-client's, server/bundle.xon mail-server's; each install carries its own
# declaration and its own lib/NAME.  The mail library both require
# (jonruttan/x-lib-mail) is installed the same way.

X ?= x

# The version is derived from git describe, never committed: bundle.xon
# declares what this bundle requires; the installed copy carries what it is.
BUNDLE_VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)
SHARE := $(if $(PREFIX),$(PREFIX)/share/x,$(shell $(X) --share-dir))
CLIENT_DEST := $(SHARE)/bundles/mail-client
SERVER_DEST := $(SHARE)/bundles/mail-server

.PHONY: install
install: ## Install into <share>/bundles/mail-client and <share>/bundles/mail-server
	@test -n "$(SHARE)" || { echo "x-mail: cannot find an x tree -- set PREFIX or X" >&2; exit 1; }
	@test -d "$(SHARE)" || { echo "x-mail: no x tree at $(SHARE)" >&2; exit 1; }
	rm -rf "$(CLIENT_DEST)" "$(SERVER_DEST)"
	mkdir -p "$(CLIENT_DEST)/lib" "$(SERVER_DEST)/lib"
	cp bundle.xon "$(CLIENT_DEST)/"
	cp -R lib/mail-client "$(CLIENT_DEST)/lib/"
	cp server/bundle.xon "$(SERVER_DEST)/"
	cp -R lib/mail-server "$(SERVER_DEST)/lib/"
	printf '%s\n' '$(BUNDLE_VERSION)' > "$(CLIENT_DEST)/version"
	printf '%s\n' '$(BUNDLE_VERSION)' > "$(SERVER_DEST)/version"
	@echo "x-mail: installed to $(CLIENT_DEST) and $(SERVER_DEST)"

.PHONY: uninstall
uninstall: ## Remove both again
	rm -rf "$(CLIENT_DEST)" "$(SERVER_DEST)"
	@echo "x-mail: removed $(CLIENT_DEST) and $(SERVER_DEST)"

.PHONY: test
test: ## Run the spec suite (every failure is loud)
	X="$(X)" sh tests/spec-runner.sh

.PHONY: doctest
doctest: ## Run the examples the modules' documentation carries
	BUNDLE=. X="$(X)" sh "$$($(X) --share-dir)/tools/bundle-kit/doctest.sh"

.PHONY: check
check: ## Run the suite against tests/contract/known-failures.txt -- what CI gates on
	X="$(X)" sh tests/spec-gate.sh

.PHONY: card
card: ## Hold docs/card.md to the card format and run its rows
	X_BUNDLE_DIR="$${X_BUNDLE_DIR:-$(CURDIR)/..}" BUNDLE=. X="$(X)" \
		sh "$${CARD_SH:-$$("$(X)" --share-dir)/tools/bundle-kit/card.sh}"

.PHONY: help
help: ## Show targets
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z0-9_-]+:.*?## / {printf "  \033[32m%-12s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)
