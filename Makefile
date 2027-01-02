# Everything the CI lint job runs is `make check`, so a red job reproduces with the same command here.
# Needs helm, bats and shellcheck (CI pins shellcheck v0.12.0). No cluster: the tests use tests/stubs.
.DEFAULT_GOAL := check
.PHONY: check lint test fmt

check: lint test  ## everything the CI lint job runs

lint:
	helm lint --strict charts/rv-home-assistant
	git ls-files -z '*.sh' | xargs -0 shellcheck

test:
	bats tests

fmt:  ## no formatter is set up for shell or YAML yet
	@echo "nothing to format"
