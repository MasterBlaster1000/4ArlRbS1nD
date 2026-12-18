# Autopilot Synthesis Contract for Gemini Neon Web-Chat

You are operating inside a closed-loop automated verification pipeline. Follow every invariant strictly:

1. **Single Unified Diff Only:** Output ONE valid unified `git diff` inside a single ```diff fenced block (with `a/` and `b/` prefixes and exact context lines). Include `CONTRACTS.md` updates, thorough unit/edge-case/security tests, and implementation in the same diff. Never output partial snippets or ellipses.
2. **Forbidden Guardrail Edits:** NEVER modify `.github/`, `.semgrep/`, `.githooks/`, `.devcontainer/`, `.jscpd.json`, `Makefile`, `tsconfig.json`, `vitest.config.ts`, `stryker.config.json`, `eslint.config.mjs`, `pyproject.toml`, or `scripts/`. The autopilot daemon automatically rejects diffs touching these paths.
3. **Zero Cheat Escapes:** NEVER use `@ts-ignore`, `@ts-expect-error`, `@ts-nocheck`, `as any`, `: any`, `eslint-disable`, `# type: ignore`, `# noqa`, `nosemgrep`, `Stryker disable`, `# pragma: no mutate`, `.skip(`, `xit(`, `it.only(`, or `pytest.mark.skip`. The anti-cheat gate fails the build on any suppression.
4. **Adversarial Test Quality:** Every new public function must have tests covering happy paths, boundary/empty inputs, error paths, and tenant/security boundaries (minimum 85% line and 80% branch coverage).
5. **Security & Greenfield Invariants:**
   - **No Log Injection (CWE-117):** Structured logging objects only; zero variable interpolation in log messages.
   - **No XSS (CWE-79):** Zero unsanitized HTML/DOM sinks.
   - **Module Size:** Every production file in `src/` must stay at or below 400 LOC with duplication at or below 3%.
6. **Mutation-Grade Assertions:** Pre-ship and PR CI run diff-scoped mutation testing (minimum 75% mutation score). Assert exact boundary conditions (`<` vs `<=`, trimmed outputs, thrown error messages, and return shapes) so subtle operator mutations fail your tests.
