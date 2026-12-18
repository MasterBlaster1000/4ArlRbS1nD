.PHONY: tdd autofix typecheck lint test anti-cheat sast clones size-check audit mutate mutate-full verify verify-full hooks feature autopilot ship undo pack pack-fix apply telemetry

tdd:
	pnpm vitest watch

autofix:
	pnpm eslint --fix src/ || true

typecheck:
	pnpm tsc --noEmit

lint:
	pnpm eslint . --max-warnings=0

test:
	pnpm vitest run --coverage

anti-cheat:
	./scripts/check-ai-cheats.sh

sast:
	SEMGREP_SEND_METRICS=off semgrep scan \
		--config .semgrep/enterprise-invariants.yml \
		--config p/owasp-top-ten \
		--config p/xss \
		--config p/typescript \
		--severity ERROR \
		--error \
		--verbose \
		src/

clones:
	npx --yes jscpd --config .jscpd.json src/

size-check:
	./scripts/check-module-size.sh

audit:
	pnpm audit --audit-level=high

mutate:
	./scripts/mutate-diff.sh

mutate-full:
	./scripts/mutate-diff.sh --full

verify: typecheck lint test anti-cheat sast clones size-check audit
	@echo "ALL ENTERPRISE GATES PASSED."

verify-full: verify mutate
	@echo "ALL ENTERPRISE + DIFF-MUTATION GATES PASSED."

feature:
	./scripts/start-feature.sh "$(SPEC)" $(FILES)

autopilot:
	AUTO_SHIP=$(AUTO_SHIP) ./scripts/autopilot.sh

ship:
	./scripts/auto-ship.sh "$(MSG)"

undo:
	git checkout -- . && git clean -fd src tests

pack:
	./scripts/pack-context.sh -t "$(TASK)" $(FILES)

pack-fix:
	./scripts/pack-fix.sh $(GATE)

apply:
	./scripts/apply-patch.sh $(PATCH)

telemetry:
	./scripts/telemetry.sh

hooks:
	git config core.hooksPath .githooks
	chmod +x .githooks/pre-push
