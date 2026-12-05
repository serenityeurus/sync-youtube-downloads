.PHONY: ci test lint test-gawk
ci: lint test

lint:
	bash -n sync-youtube-downloads tests/test.sh
	if command -v shellcheck >/dev/null; then shellcheck sync-youtube-downloads tests/test.sh; fi

test:
	tests/test.sh

# The full suite again with gawk as the awk the script runs (issue #21). The
# script calls plain "awk", so a temp dir with an "awk" symlink to gawk goes
# first on PATH; the script itself is unchanged. The suite runs in
# GAWK_LOCALE, and SYD_TEST_MULTIBYTE_LOCALE makes its BOM cases also run
# with gawk forced into that locale: the script pins LC_ALL=C for awk, so
# without that gawk reads bytes and length(bom) is never 1. tests/test.sh
# fails if gawk doesn't count the BOM as one character there.
# Needs gawk: apt-get install gawk (Debian) or brew install gawk (macOS).
# Example: make test-gawk GAWK=/opt/homebrew/bin/gawk GAWK_LOCALE=en_US.UTF-8
GAWK ?= gawk
GAWK_LOCALE ?= C.UTF-8
test-gawk:
	@set -e; \
	gawk_path=$$(command -v "$(GAWK)") || { echo "test-gawk: $(GAWK) not found; install gawk or set GAWK=<path>" >&2; exit 1; }; \
	shim_dir=$$(mktemp -d); trap 'rm -rf "$$shim_dir"' EXIT; \
	chmod 755 "$$shim_dir"; ln -s "$$gawk_path" "$$shim_dir/awk"; \
	PATH="$$shim_dir:$$PATH"; export PATH; \
	echo "test-gawk: awk = $$(command -v awk) -> $$gawk_path"; \
	awk --version 2>&1 | sed -n 1p; \
	echo "test-gawk: LC_ALL=$(GAWK_LOCALE) LANG=$(GAWK_LOCALE) SYD_TEST_MULTIBYTE_LOCALE=$(GAWK_LOCALE)"; \
	LC_ALL="$(GAWK_LOCALE)" LANG="$(GAWK_LOCALE)" SYD_TEST_MULTIBYTE_LOCALE="$(GAWK_LOCALE)" tests/test.sh
