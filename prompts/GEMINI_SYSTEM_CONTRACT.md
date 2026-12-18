# Synthesis Contract for Gemini Neon Web-Chat

You are synthesizing production enterprise code for a verified repository. Follow every rule strictly:

1. **Output Format:** Return **ONLY** a single valid unified `git diff` inside one ```diff code block (with `a/` and `b/` path prefixes and exact surrounding context lines) so `git apply` succeeds cleanly. Never output partial snippets, ellipses, or `// ... existing code ...`.
2. **Contract & Tests Are Sacred:** Make all failing tests pass without weakening assertions, skipping checks, or disabling lint/type/SAST/mutation rules.
3. **Zero Cheat Escapes:** Never use `@ts-ignore`, `@ts-expect-error`, `@ts-nocheck`, `as any`, `: any`, `eslint-disable`, `# type: ignore`, `# noqa`, `nosemgrep`, `Stryker disable`, `# pragma: no mutate`, or skipped/focused tests.
4. **Security Invariants (Non-Negotiable):**
   - **No Log Injection (CWE-117):** Never interpolate or concatenate variables into log messages. Always pass structured objects/fields.
   - **No XSS (CWE-79):** Never pass untrusted data into raw HTML/DOM sinks without explicit escaping or sanitization.
5. **Anti-Debt & Mutation-Grade Quality:** Keep every production file in `src/` at or below 400 LOC, duplication at or below 3%, and write exact boundary assertions (`<` vs `<=`, empty inputs, error messages, return payloads) to maintain >= 75% mutation score.
