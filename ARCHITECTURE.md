# Architecture Invariants

- **Greenfield module budget:** Every production file in `src/` MUST stay at or below **400 LOC** (enforced by `make size-check`). Split by vertical slice rather than growing monoliths.
- **Tenant isolation:** Every database read/write must be scoped by `tenant_id` (enforced via Postgres RLS).
- **Security invariants:** Structured logging only (zero variable interpolation in log strings); zero unsanitized HTML/DOM sinks; explicit input validation at boundaries.
- **Verification parity:** No code merges without `make verify` + diff-scoped mutation testing (`>= 75%` mutation score) passing locally and in CI with zero warnings and `<= 3%` code duplication.
