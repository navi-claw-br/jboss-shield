SHELL := /usr/bin/env bash
ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

.PHONY: test test-unit test-e2e lint

test: test-unit

test-unit:
	@bash tests/test-unit.sh

test-e2e:
	@bash tests/e2e-wildfly.sh

lint:
	@set -e; for f in bin/jboss-shield hardening/apply.sh hardening/lib/common.sh hardening/modules/*.sh tests/*.sh; do bash -n "$$f"; done; echo "bash -n OK"
