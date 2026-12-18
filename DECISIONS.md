# Architecture Decision Records (ADRs)

## ADR-001: Closed-Loop Three-Tool Autopilot & Mutation Verification
- **Status:** Accepted
- **Decision:** Keep Gemini Neon web-chat threads disposable and under 12K input tokens. Enforce identical local (`make verify-full`) and CI gates covering strict types, TDD coverage (>= 85% lines, >= 80% branches), anti-cheat suppression scanning, Semgrep SAST (XSS + log injection), jscpd clone cap (<= 3%), module size cap (<= 400 LOC), high/critical CVE audits, and diff-scoped incremental mutation testing (>= 75%).
