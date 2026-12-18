.DEFAULT_GOAL := setup

NIM ?= nim
TEST_RUNNER ?=
ifeq ($(OS),Windows_NT)
EXEEXT ?= .exe
endif

FIXTURES = $(addprefix build/,$(addsuffix $(EXEEXT),fixture-agent raw-agent session-agent features-agent features-raw coverage-agent coverage-raw))
TESTS = test_protocol test_stdio test_sessions test_features test_coverage test_delivery

.PHONY: setup check test test-arc test-orc integration-setup integration-test integration-test-codex integration-test-grok integration-test-claude examples $(FIXTURES) build/agent-relay$(EXEEXT)

setup:
	nimby sync nimby.lock

check:
	$(NIM) check src/acport.nim

build/fixture-agent$(EXEEXT): tests/fixtures/agent.nim src/acport.nim src/acport/*.nim
	mkdir -p build
	$(NIM) c --out:$@ $<

build/raw-agent$(EXEEXT): tests/fixtures/raw_agent.nim
	mkdir -p build
	$(NIM) c --out:$@ $<

build/session-agent$(EXEEXT): tests/fixtures/session_agent.nim src/acport.nim src/acport/*.nim
	mkdir -p build
	$(NIM) c --out:$@ $<

build/features-agent$(EXEEXT): tests/fixtures/features_agent.nim src/acport.nim src/acport/*.nim
	mkdir -p build
	$(NIM) c --out:$@ $<

build/features-raw$(EXEEXT): tests/fixtures/features_raw.nim
	mkdir -p build
	$(NIM) c --out:$@ $<

build/coverage-agent$(EXEEXT): tests/fixtures/coverage_agent.nim src/acport.nim src/acport/*.nim
	mkdir -p build
	$(NIM) c --out:$@ $<

build/coverage-raw$(EXEEXT): tests/fixtures/coverage_raw.nim
	mkdir -p build
	$(NIM) c --out:$@ $<

test: $(FIXTURES) build/agent-relay$(EXEEXT)
	set -e; for name in $(TESTS); do \
		$(NIM) c --out:build/$$name$(EXEEXT) tests/$$name.nim; \
		$(TEST_RUNNER) ./build/$$name$(EXEEXT); \
	done

test-arc:
	ACPORT_TEST_MM=arc $(MAKE) test

test-orc:
	ACPORT_TEST_MM=orc $(MAKE) test

build/agent-relay$(EXEEXT): tests/agent_relay.nim tests/agent_profiles.nim src/acport.nim src/acport/*.nim
	mkdir -p build
	$(NIM) c --out:$@ $<

integration-setup:
	npm install --prefix build/integration-tools --ignore-scripts --no-audit --no-fund --save-exact @agentclientprotocol/codex-acp@2.6.0 @agentclientprotocol/claude-agent-acp@0.106.0

integration-test: integration-test-codex integration-test-grok integration-test-claude

integration-test-codex: build/agent-relay$(EXEEXT)
	$(NIM) r --out:build/integration_codex$(EXEEXT) tests/integration_codex.nim

integration-test-grok: build/agent-relay$(EXEEXT)
	$(NIM) r --out:build/integration_grok$(EXEEXT) tests/integration_grok.nim

integration-test-claude: build/agent-relay$(EXEEXT)
	$(NIM) r --out:build/integration_claude$(EXEEXT) tests/integration_claude.nim

examples:
	mkdir -p build
	$(NIM) c --out:build/example-agent$(EXEEXT) examples/agent.nim
	$(NIM) c --out:build/example-client$(EXEEXT) examples/client.nim
