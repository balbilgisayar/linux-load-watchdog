JOBS ?= $(shell nproc)
# bats needs GNU parallel to run jobs concurrently.
BATS_FLAGS ?= $(if $(shell command -v parallel),--jobs $(JOBS))

.PHONY: check test lint

check: lint test

test:
	bats $(BATS_FLAGS) tests

lint:
	shellcheck bin/linux-load-watchdog install.sh lib/*.sh lib/adapters/*/*.sh tests/*.bash
	shellcheck --shell=bats --exclude=SC2016 tests/*.bats
