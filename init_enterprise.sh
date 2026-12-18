#!/usr/bin/env bash
set -euo pipefail

STACK="ts"
FORCE=false
TAB="$(printf '\t')"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --stack)
      STACK="${2:-}"
      shift 2
      ;;
    --force)
      FORCE=true
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--stack ts|py] [--force]"
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      echo "Usage: $0 [--stack ts|py] [--force]" >&2
      exit 1
      ;;
  esac
done

if [[ "$STACK" != "ts" && "$STACK" != "py" ]]; then
  echo "Error: --stack must be 'ts' or 'py' (got '$STACK')." >&2
  exit 1
fi

if [[ "$FORCE" == false && ( -f "Makefile" || -f ".devcontainer/devcontainer.json" || -f "scripts/autopilot.sh" ) ]]; then
  echo "Error: Blueprint files already exist. Re-run with --force to overwrite." >&2
  exit 1
fi

echo "==> Initializing Unified 3-Tool Enterprise Autopilot Blueprint (stack: $STACK)"

mkdir -p .devcontainer .semgrep .github/workflows .githooks prompts scripts reports/history
: > reports/inbox.diff

# ------------------------------------------------------------------------------
# 1. Git repository & .gitignore
# ------------------------------------------------------------------------------
if [[ ! -d .git ]]; then
  git init -b main >/dev/null 2>&1 || git init >/dev/null
fi

cat << 'EOF' > .gitignore
# Dependencies & environments
node_modules/
.venv/
__pycache__/
*.pyc

# Build, coverage, scanner, mutation cache & ephemeral Gemini artifacts
dist/
build/
coverage/
reports/
.coverage
htmlcov/
.mypy_cache/
.pytest_cache/
.ruff_cache/
semgrep.sarif

# Environment secrets
.env
.env.*
!.env.example
EOF

# ------------------------------------------------------------------------------
# 2. GitHub Codespaces Devcontainer
# ------------------------------------------------------------------------------
if [[ "$STACK" == "ts" ]]; then
  POST_CREATE="bash -c 'curl -LsSf https://astral.sh/uv/install.sh | sh && ~/.local/bin/uv tool install semgrep && npm install -g jscpd && (test -f package.json && pnpm install || true) && git config core.hooksPath .githooks'"
else
  POST_CREATE="bash -c 'curl -LsSf https://astral.sh/uv/install.sh | sh && ~/.local/bin/uv tool install semgrep && npm install -g jscpd && (test -f pyproject.toml && ~/.local/bin/uv sync || true) && git config core.hooksPath .githooks'"
fi

cat << EOF > .devcontainer/devcontainer.json
{
  "name": "Enterprise SaaS 3-Tool Autopilot (${STACK})",
  "image": "mcr.microsoft.com/devcontainers/base:ubuntu-24.04",
  "features": {
    "ghcr.io/devcontainers/features/node:1": {
      "version": "22",
      "pnpmVersion": "latest"
    },
    "ghcr.io/devcontainers/features/python:1": {
      "version": "3.12"
    },
    "ghcr.io/devcontainers/features/github-cli:1": {}
  },
  "containerEnv": {
    "SEMGREP_SEND_METRICS": "off",
    "CI": "false"
  },
  "postCreateCommand": "${POST_CREATE}",
  "customizations": {
    "vscode": {
      "settings": {
        "typescript.tsdk": "node_modules/typescript/lib",
        "editor.formatOnSave": true,
        "files.trimTrailingWhitespace": true
      },
      "extensions": [
        "dbaeumer.vscode-eslint",
        "esbenp.prettier-vscode",
        "vitest.explorer",
        "semgrep.semgrep",
        "ms-python.python",
        "charliermarsh.ruff"
      ]
    }
  },
  "remoteUser": "vscode"
}
EOF

# ------------------------------------------------------------------------------
# 3. Custom Offline Semgrep Rules (XSS & Log Injection Invariants)
# ------------------------------------------------------------------------------
cat << 'EOF' > .semgrep/enterprise-invariants.yml
rules:
  - id: enterprise-ts-log-injection
    languages: [typescript, javascript]
    severity: ERROR
    message: >
      Potential log injection (CWE-117): Do not concatenate or interpolate
      variables into log messages. Use structured logging objects instead, e.g.,
      logger.info({ userId }, "user_authenticated").
    metadata:
      cwe: "CWE-117: Improper Output Neutralization for Logs"
      owasp: "A09:2021 - Security Logging and Monitoring Failures"
    patterns:
      - pattern-either:
          - pattern: $LOGGER.$METHOD(`...${$VAR}...`, ...)
          - pattern: $LOGGER.$METHOD($A +$B, ...)
      - metavariable-regex:
          metavariable: $LOGGER
          regex: ^(console|log|logger|pino|winston)$
      - metavariable-regex:
          metavariable: $METHOD
          regex: ^(log|info|warn|error|debug|fatal|trace)$

  - id: enterprise-ts-dom-xss-taint
    mode: taint
    languages: [typescript, javascript]
    severity: ERROR
    message: >
      Untrusted data reaches an HTML/DOM sink without sanitization (CWE-79).
      Encode output or pass through DOMPurify.sanitize() first.
    metadata:
      cwe: "CWE-79: Cross-site Scripting (XSS)"
      owasp: "A03:2021 - Injection"
    pattern-sources:
      - pattern: req.$FIELD
      - pattern: request.$FIELD
      - pattern: window.location.$FIELD
      - pattern: searchParams.get(...)
    pattern-sanitizers:
      - pattern: DOMPurify.sanitize(...)
      - pattern: escapeHtml(...)
    pattern-sinks:
      - pattern: $EL.innerHTML =$SINK
      - pattern: document.write($SINK)
      - pattern: "dangerouslySetInnerHTML={{ __html: $SINK }}"
      - pattern: res.send($SINK)

  - id: enterprise-py-log-injection
    languages: [python]
    severity: ERROR
    message: >
      Potential log injection (CWE-117): Avoid f-strings, .format(), or string
      concatenation in logger calls. Pass structured fields via extra={} or structlog.
    metadata:
      cwe: "CWE-117: Improper Output Neutralization for Logs"
    patterns:
      - pattern-either:
          - pattern: $LOGGER.$METHOD(f"...", ...)
          - pattern: $LOGGER.$METHOD("...".format(...), ...)
          - pattern: $LOGGER.$METHOD($A +$B, ...)
      - metavariable-regex:
          metavariable: $LOGGER
          regex: ^(logging|log|logger)$
      - metavariable-regex:
          metavariable: $METHOD
          regex: ^(debug|info|warning|warn|error|critical|exception)$

  - id: enterprise-py-unsafe-html-xss
    languages: [python]
    severity: ERROR
    message: >
      Potential XSS (CWE-79): Marking dynamic content safe or interpolating
      into raw HTMLResponse bypasses auto-escaping. Use escaped templates or nh3.clean().
    metadata:
      cwe: "CWE-79: Cross-site Scripting (XSS)"
    pattern-either:
      - pattern: mark_safe($VAR)
      - pattern: Markup(f"...")
      - pattern: HTMLResponse(f"...", ...)
EOF

# ------------------------------------------------------------------------------
# 4. Code-Clone Detection Gate (.jscpd.json)
# ------------------------------------------------------------------------------
cat << 'EOF' > .jscpd.json
{
  "threshold": 3,
  "minLines": 5,
  "minTokens": 50,
  "mode": "strict",
  "reporters": ["console", "json"],
  "output": "./reports/jscpd",
  "gitignore": true,
  "ignore": [
    "**/node_modules/**",
    "**/.venv/**",
    "**/dist/**",
    "**/build/**",
    "**/coverage/**",
    "**/migrations/**",
    "**/*.test.ts",
    "**/*.spec.ts",
    "**/tests/**"
  ]
}
EOF

# ------------------------------------------------------------------------------
# 5. Pre-push Verification Hook & HITL PR Template
# ------------------------------------------------------------------------------
cat << 'EOF' > .githooks/pre-push
#!/usr/bin/env bash
set -euo pipefail
echo "==> Running pre-push enterprise verification gates..."
make verify
EOF
chmod +x .githooks/pre-push
git config core.hooksPath .githooks

cat << 'EOF' > .github/pull_request_template.md
## Summary
<!-- Describe the vertical slice and reference CONTRACTS.md -->

## Verification & Governance Sign-Off
- [ ] **Automated Gates:** `make verify-full` passed locally (strict types, lint, TDD coverage, anti-cheat, Semgrep XSS/log-injection SAST, jscpd <= 3%, module size <= 400 LOC, CVE audit, diff-scoped mutation >= 75%).
- [ ] **Contract Updated:** `CONTRACTS.md` reflects any changed interfaces or invariants.
- [ ] **No Guardrail Bypasses:** Zero unapproved suppressions (`@ts-ignore`, `as any`, `nosemgrep`, `# noqa`, `Stryker disable`, `# pragma: no mutate`).
EOF

# ------------------------------------------------------------------------------
# 6. Living Repo Context Files & Gemini Neon System Contracts
# ------------------------------------------------------------------------------
cat << 'EOF' > ARCHITECTURE.md
# Architecture Invariants

- **Greenfield module budget:** Every production file in `src/` MUST stay at or below **400 LOC** (enforced by `make size-check`). Split by vertical slice rather than growing monoliths.
- **Tenant isolation:** Every database read/write must be scoped by `tenant_id` (enforced via Postgres RLS).
- **Security invariants:** Structured logging only (zero variable interpolation in log strings); zero unsanitized HTML/DOM sinks; explicit input validation at boundaries.
- **Verification parity:** No code merges without `make verify` + diff-scoped mutation testing (`>= 75%` mutation score) passing locally and in CI with zero warnings and `<= 3%` code duplication.
EOF

cat << 'EOF' > CONTRACTS.md
# Interface & Data Contracts

Canonical API schemas, migrations, and module signatures live here. Keep entries concise so prompts stay within the 12K-token budget.

## Health Contract
- `checkHealth(service: string, now?: Date) -> { status: "ok", service: string, timestamp: string }`
- Trims surrounding whitespace; rejects empty or whitespace-only service names.
EOF

cat << 'EOF' > DECISIONS.md
# Architecture Decision Records (ADRs)

## ADR-001: Closed-Loop Three-Tool Autopilot & Mutation Verification
- **Status:** Accepted
- **Decision:** Keep Gemini Neon web-chat threads disposable and under 12K input tokens. Enforce identical local (`make verify-full`) and CI gates covering strict types, TDD coverage (>= 85% lines, >= 80% branches), anti-cheat suppression scanning, Semgrep SAST (XSS + log injection), jscpd clone cap (<= 3%), module size cap (<= 400 LOC), high/critical CVE audits, and diff-scoped incremental mutation testing (>= 75%).
EOF

cat << 'EOF' > prompts/GEMINI_SYSTEM_CONTRACT.md
# Synthesis Contract for Gemini Neon Web-Chat

You are synthesizing production enterprise code for a verified repository. Follow every rule strictly:

1. **Output Format:** Return **ONLY** a single valid unified `git diff` inside one ```diff code block (with `a/` and `b/` path prefixes and exact surrounding context lines) so `git apply` succeeds cleanly. Never output partial snippets, ellipses, or `// ... existing code ...`.
2. **Contract & Tests Are Sacred:** Make all failing tests pass without weakening assertions, skipping checks, or disabling lint/type/SAST/mutation rules.
3. **Zero Cheat Escapes:** Never use `@ts-ignore`, `@ts-expect-error`, `@ts-nocheck`, `as any`, `: any`, `eslint-disable`, `# type: ignore`, `# noqa`, `nosemgrep`, `Stryker disable`, `# pragma: no mutate`, or skipped/focused tests.
4. **Security Invariants (Non-Negotiable):**
   - **No Log Injection (CWE-117):** Never interpolate or concatenate variables into log messages. Always pass structured objects/fields.
   - **No XSS (CWE-79):** Never pass untrusted data into raw HTML/DOM sinks without explicit escaping or sanitization.
5. **Anti-Debt & Mutation-Grade Quality:** Keep every production file in `src/` at or below 400 LOC, duplication at or below 3%, and write exact boundary assertions (`<` vs `<=`, empty inputs, error messages, return payloads) to maintain >= 75% mutation score.
EOF

cat << 'EOF' > prompts/GEMINI_AUTOPILOT_CONTRACT.md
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
EOF

# ------------------------------------------------------------------------------
# 7. All Bridge, Guardrail, Autopilot, Mutation & Telemetry Scripts
# ------------------------------------------------------------------------------

# 7a. Greenfield Module Size Gate (<= 400 LOC per production file)
cat << 'EOF' > scripts/check-module-size.sh
#!/usr/bin/env bash
set -euo pipefail

MAX_LOC="${MAX_LOC:-400}"
VIOLATIONS=0

if [[ ! -d src ]]; then
  echo "No src/ directory found; skipping module size check."
  exit 0
fi

while IFS= read -r -d '' file; do
  case "$file" in
    *.test.ts|*.spec.ts|*.test.js|*.spec.js|*/test_*.py|*_test.py)
      continue
      ;;
  esac
  lines="$(wc -l < "$file" | tr -d ' ')"
  if (( lines > MAX_LOC )); then
    echo "ERROR: $file has ${lines} lines (greenfield limit:${MAX_LOC} LOC). Split into smaller vertical slices." >&2
    VIOLATIONS=$((VIOLATIONS + 1))
  fi
done < <(find src -type f \(-name '*.ts' -o -name '*.tsx' -o -name '*.js' -o -name '*.py'\) -print0)

if (( VIOLATIONS > 0 )); then
  echo "Module size gate failed (${VIOLATIONS} file(s) over${MAX_LOC} LOC)." >&2
  exit 1
fi

echo "Module size gate passed (all production modules <= ${MAX_LOC} LOC)."
EOF
chmod +x scripts/check-module-size.sh

# 7b. Anti-Cheat Gate (Blocks Suppressions, `any` Escapes, Skipped Tests & Mutation Disables)
cat << 'EOF' > scripts/check-ai-cheats.sh
#!/usr/bin/env bash
set -euo pipefail

python3 - << 'PY'
import pathlib, re, sys

PATTERNS = [
    ("TS suppression", re.compile(r"@ts-(ignore|expect-error|nocheck)")),
    ("TS any escape", re.compile(r"(:\s*any\b|\bas\s+any\b)")),
    ("ESLint disable", re.compile(r"eslint-disable")),
    ("Semgrep bypass", re.compile(r"nosemgrep")),
    ("Mutation bypass (Stryker)", re.compile(r"Stryker\s+disable")),
    ("Mutation bypass (mutmut)", re.compile(r"#\s*pragma:\s*no\s+mutate\b")),
    ("Python type/lint bypass", re.compile(r"#\s*(type:\s*ignore|noqa|nosec)\b")),
    ("Skipped or focused test", re.compile(r"\b(it|test|describe)\.(skip|only)\s*\(|\bx(it|test|describe)\s*\(|pytest\.mark\.(skip|xfail)")),
]

roots = [p for p in (pathlib.Path("src"), pathlib.Path("tests")) if p.exists()]
violations = []

for root in roots:
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.suffix not in {".ts", ".tsx", ".js", ".py"}:
            continue
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            if "HITL-APPROVED:" in line:
                continue
            for label, rx in PATTERNS:
                if rx.search(line):
                    violations.append(f"{path}:{lineno}: [{label}] {line.strip()}")

if violations:
    print("ERROR: Anti-cheat gate blocked AI guardrail suppressions:", file=sys.stderr)
    for v in violations:
        print(f"  - {v}", file=sys.stderr)
    print("Fix the underlying issue instead of silencing checks (or annotate genuinely required exceptions with HITL-APPROVED:).", file=sys.stderr)
    sys.exit(1)

print("Anti-cheat gate passed (zero guardrail suppressions or skipped tests).")
PY
EOF
chmod +x scripts/check-ai-cheats.sh

# 7c. Universal Clipboard Bridge (OSC 52 for GitHub Codespaces + OS Fallbacks)
cat << 'EOF' > scripts/copy-clipboard.sh
#!/usr/bin/env bash
set -euo pipefail

FILE="${1:-}"
if [[ -z "$FILE" \vert{}\vert{} ! -f "$FILE" ]]; then
  echo "Usage: $0 <file>" >&2
  exit 1
fi

COPIED=false

if command -v pbcopy >/dev/null 2>&1; then
  pbcopy < "$FILE" && COPIED=true
elif command -v wl-copy >/dev/null 2>&1; then
  wl-copy < "$FILE" && COPIED=true
elif command -v xclip >/dev/null 2>&1; then
  xclip -selection clipboard < "$FILE" && COPIED=true
elif command -v clip.exe >/dev/null 2>&1; then
  clip.exe < "$FILE" && COPIED=true
fi

if [[ "$COPIED" == false && -w /dev/tty ]]; then
  SIZE="$(wc -c < "$FILE" | tr -d ' ')"
  if (( SIZE <= 65000 )); then
    python3 - "$FILE" << 'PY' > /dev/tty 2>/dev/null && COPIED=true || true
import base64, sys
payload = open(sys.argv[1], "rb").read()
encoded = base64.b64encode(payload).decode("ascii")
sys.stdout.write(f"\033]52;c;{encoded}\a")
sys.stdout.flush()
PY
  fi
fi

if [[ "$COPIED" == true ]]; then
  echo "==> Copied $FILE to clipboard. Switch to Gemini Neon and press Ctrl+V."
else
  echo "==> Ready at $FILE (open and copy into Gemini Neon)."
fi
EOF
chmod +x scripts/copy-clipboard.sh

# 7d. One-Shot Feature Spec Packer (`make feature SPEC="..."`)
cat << 'EOF' > scripts/start-feature.sh
#!/usr/bin/env bash
set -euo pipefail

SPEC="${1:-}"
shift || true
FILES=("$@")
BUDGET="${TOKEN_BUDGET:-12000}"
OUT_FILE="reports/outbox.md"

if [[ -z "$SPEC" ]]; then
  echo "Usage: make feature SPEC=\"Describe feature & acceptance criteria\" [FILES=\"src/foo.ts\"]" >&2
  exit 1
fi

mkdir -p reports
printf '%s\n' "$SPEC" > reports/.current-spec.txt

TREE="$(find src tests -maxdepth 3 -type f 2>/dev/null | sort || true)"

{
  cat prompts/GEMINI_AUTOPILOT_CONTRACT.md
  printf '\n---\n\n## Feature Specification\n%s\n\n' "$SPEC"
  printf '## Current Repository Tree (`src/` & `tests/`)\n```text\n%s\n```\n\n' "${TREE:-"(empty)"}"

  for doc in ARCHITECTURE.md CONTRACTS.md; do
    if [[ -f "$doc" ]]; then
      printf '## Repo Context: %s\n```markdown\n' "$doc"
      cat "$doc"
      printf '\n```\n\n'
    fi
  done

  if [[ ${#FILES[@]} -gt 0 ]]; then
    printf '## Referenced Files (Exact Current State)\n\n'
    for f in "${FILES[@]}"; do
      [[ -f "$f" ]] || continue
      printf '### File: `%s`\n```text\n' "$f"
      cat "$f"
      printf '\n```\n\n'
    done
  fi
} > "$OUT_FILE"

CHARS="$(wc -c < "$OUT_FILE" | tr -d ' ')"
EST_TOKENS=$(( (CHARS + 3) / 4 ))
echo "==> Feature prompt packed into $OUT_FILE (~${EST_TOKENS} tokens / budget:${BUDGET})"

if (( EST_TOKENS > BUDGET )); then
  echo "ERROR: Prompt exceeds ${BUDGET}-token context-rot budget. Prune FILES or tighten CONTRACTS.md." >&2
  exit 1
fi

./scripts/copy-clipboard.sh "$OUT_FILE"
echo "==> Next: Paste into a FRESH Gemini Neon chat, copy response, paste into reports/inbox.diff and save."
EOF
chmod +x scripts/start-feature.sh

# 7e. Manual Token-Budgeted Context Packer (`make pack TASK="..."`)
cat << 'EOF' > scripts/pack-context.sh
#!/usr/bin/env bash
set -euo pipefail

BUDGET="${TOKEN_BUDGET:-12000}"
TASK=""
FORCE_BUDGET=false
OUT_FILE="reports/gemini-prompt.md"
FILES=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -t|--task)
      TASK="${2:-}"
      shift 2
      ;;
    -b|--budget)
      BUDGET="${2:-12000}"
      shift 2
      ;;
    -o|--output)
      OUT_FILE="${2:-reports/gemini-prompt.md}"
      shift 2
      ;;
    --force)
      FORCE_BUDGET=true
      shift
      ;;
    -h|--help)
      echo "Usage: $0 -t \"Task description\" [-b 12000] [--force] [file1 file2 ...]"
      exit 0
      ;;
    *)
      FILES+=("$1")
      shift
      ;;
  esac
done

if [[ -z "$TASK" ]]; then
  echo "Error: Provide a task with -t \"...\" (e.g., make pack TASK=\"Implement invoice voiding\" FILES=\"src/invoice.ts src/invoice.test.ts\")" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT_FILE")"

if [[ ${#FILES[@]} -eq 0 ]]; then
  if git rev-parse --verify HEAD >/dev/null 2>&1; then
    while IFS= read -r f; do
      [[ -f "$f" ]] && FILES+=("$f")
    done < <({ git diff --name-only HEAD -- src tests 2>/dev/null || true; git ls-files --others --exclude-standard -- src tests 2>/dev/null || true; } | sort -u)
  else
    while IFS= read -r f; do
      [[ -f "$f" ]] && FILES+=("$f")
    done < <(find src tests -type f 2>/dev/null | sort)
  fi
fi

{
  cat prompts/GEMINI_SYSTEM_CONTRACT.md
  printf '\n---\n\n## Task\n%s\n\n' "$TASK"
  for doc in ARCHITECTURE.md CONTRACTS.md; do
    if [[ -f "$doc" ]]; then
      printf '## Repo Context: %s\n```markdown\n' "$doc"
      cat "$doc"
      printf '\n```\n\n'
    fi
  done

  if [[ ${#FILES[@]} -gt 0 ]]; then
    printf '## Target Files (Exact Current State)\n\n'
    for f in "${FILES[@]}"; do
      if [[ ! -f "$f" ]]; then
        echo "Warning: Skipping missing file '$f'" >&2
        continue
      fi
      printf '### File: `%s`\n```text\n' "$f"
      cat "$f"
      printf '\n```\n\n'
    done
  fi
} > "$OUT_FILE"

CHARS="$(wc -c < "$OUT_FILE" | tr -d ' ')"
EST_TOKENS=$(( (CHARS + 3) / 4 ))

echo "==> Packed context into $OUT_FILE (~${EST_TOKENS} tokens / budget: ${BUDGET})"
for f in prompts/GEMINI_SYSTEM_CONTRACT.md ARCHITECTURE.md CONTRACTS.md "${FILES[@]}"; do
  if [[ -f "$f" ]]; then
    fc="$(wc -c < "$f" | tr -d ' ')"
    ft=$(( (fc + 3) / 4 ))
    printf "    - %-38s ~%5d tokens\n" "$f" "$ft"
  fi
done

if (( EST_TOKENS > BUDGET )) && [[ "$FORCE_BUDGET" == false ]]; then
  echo "ERROR: Prompt (~${EST_TOKENS} tokens) exceeds context-rot budget (${BUDGET})." >&2
  echo "Prune target FILES or tighten CONTRACTS.md, or re-run with --force." >&2
  exit 1
fi

./scripts/copy-clipboard.sh "$OUT_FILE"
EOF
chmod +x scripts/pack-context.sh

# 7f. Targeted Error-Trace Repair Packer (`make pack-fix [GATE=mutate]`)
cat << 'EOF' > scripts/pack-fix.sh
#!/usr/bin/env bash
set -euo pipefail

GATE="${1:-verify}"
BUDGET="${TOKEN_BUDGET:-12000}"
LOG_FILE="reports/last-verify.log"
OUT_FILE="reports/gemini-fix-prompt.md"

mkdir -p reports

echo "==> Running 'make ${GATE}' to capture deterministic verification status..."
set +e
make "$GATE" > "$LOG_FILE" 2>&1
STATUS=$?
set -e

if (( STATUS == 0 )); then
  echo "==> 'make ${GATE}' PASSED. No repair prompt needed."
  exit 0
fi

echo "==> 'make ${GATE}' FAILED (exit ${STATUS}). Packing minimal repair bundle..."

{
  cat prompts/GEMINI_SYSTEM_CONTRACT.md
  printf '\n---\n\n## Repair Task\nFix the verification failure below with the minimal unified `git diff` needed to make `make %s` pass without weakening tests, types, mutation assertions, or security gates.\n\n' "$GATE"
  printf '## Failing Verification Trace (last 120 lines)\n```text\n'
  tail -n 120 "$LOG_FILE"
  printf '\n```\n\n'

  if git rev-parse --verify HEAD >/dev/null 2>&1; then
    DIFF_CONTENT="$(git diff HEAD -- src tests 2>/dev/null || true)"
    if [[ -n "$DIFF_CONTENT" ]]; then
      printf '## Current Uncommitted Diff\n```diff\n%s\n```\n\n' "$DIFF_CONTENT"
    fi
    while IFS= read -r f; do
      if [[ -f "$f" ]]; then
        printf '### Changed File: `%s`\n```text\n' "$f"
        cat "$f"
        printf '\n```\n\n'
      fi
    done < <({ git diff --name-only HEAD -- src tests 2>/dev/null || true; git ls-files --others --exclude-standard -- src tests 2>/dev/null || true; } | sort -u)
  else
    while IFS= read -r f; do
      if [[ -f "$f" ]]; then
        printf '### Current File: `%s`\n```text\n' "$f"
        cat "$f"
        printf '\n```\n\n'
      fi
    done < <(find src tests -type f 2>/dev/null | sort)
  fi
} > "$OUT_FILE"

CHARS="$(wc -c < "$OUT_FILE" | tr -d ' ')"
EST_TOKENS=$(( (CHARS + 3) / 4 ))

echo "==> Repair prompt written to $OUT_FILE (~${EST_TOKENS} tokens / budget: ${BUDGET})"
if (( EST_TOKENS > BUDGET )); then
  echo "WARNING: Repair bundle exceeds ${BUDGET} tokens; trim unrelated modified files before pasting." >&2
fi

./scripts/copy-clipboard.sh "$OUT_FILE"
EOF
chmod +x scripts/pack-fix.sh

# 7g. Manual Patch Applier (`make apply [PATCH=reports/patch.diff]`)
cat << 'EOF' > scripts/apply-patch.sh
#!/usr/bin/env bash
set -euo pipefail

PATCH_FILE="${1:-reports/patch.diff}"
CLEAN_PATCH="reports/.clean.patch"

if [[ ! -s "$PATCH_FILE" ]]; then
  echo "Error: Patch file '$PATCH_FILE' is missing or empty." >&2
  echo "Paste Gemini Neon's diff output into '$PATCH_FILE' and re-run 'make apply'." >&2
  exit 1
fi

tr -d '\r' < "$PATCH_FILE" | awk '
  NR==1 && /^```/ { next }
  { lines[++n] = $0 }
  END {
    if (n > 0 && lines[n] ~ /^```[[:space:]]*$/) { n-- }
    for (i = 1; i <= n; i++) print lines[i]
  }
' > "$CLEAN_PATCH"

echo "==> Validating patch with git apply --check..."
if ! git apply --check "$CLEAN_PATCH"; then
  echo "ERROR: Patch does not apply cleanly. Working tree was NOT modified." >&2
  exit 1
fi

git apply "$CLEAN_PATCH"
rm -f "$CLEAN_PATCH"
echo "==> Patch applied cleanly. Running 'make verify'..."
make verify
EOF
chmod +x scripts/apply-patch.sh

# 7h. Diff-Scoped Incremental Mutation Runner (StrykerJS for TS / mutmut 3.x for Python)
cat << 'EOF' > scripts/mutate-diff.sh
#!/usr/bin/env bash
set -euo pipefail

MODE="diff"
BASE_REF="${MUTATION_BASE:-}"
THRESHOLD="${MUTATION_MIN:-75}"
WORKERS="${MUTATION_WORKERS:-4}"
SUMMARY_FILE="reports/mutation-summary.md"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --full)
      MODE="full"
      shift
      ;;
    --base)
      BASE_REF="${2:-}"
      shift 2
      ;;
    --min)
      THRESHOLD="${2:-75}"
      shift 2
      ;;
    *)
      echo "Usage: $0 [--full] [--base <git-ref>] [--min <percent>]" >&2
      exit 1
      ;;
  esac
done

mkdir -p reports

if [[ -f "package.json" ]]; then
  STACK="ts"
elif [[ -f "pyproject.toml" ]]; then
  STACK="py"
else
  echo "Error: Could not detect TypeScript or Python project." >&2
  exit 1
fi

resolve_diff_base() {
  if [[ -n "$BASE_REF" ]]; then
    if git rev-parse --verify "$BASE_REF" >/dev/null 2>&1; then
      git merge-base "$BASE_REF" HEAD 2>/dev/null || echo "$BASE_REF"
      return
    fi
  fi
  if [[ -n "${GITHUB_BASE_REF:-}" ]] && git rev-parse --verify "origin/${GITHUB_BASE_REF}" >/dev/null 2>&1; then
    git merge-base "origin/${GITHUB_BASE_REF}" HEAD
    return
  fi
  for candidate in origin/main main origin/master master; do
    if git rev-parse --verify "$candidate" >/dev/null 2>&1; then
      local cur
      cur="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")"
      if [[ "$cur" != "$candidate" ]]; then
        git merge-base "$candidate" HEAD 2>/dev/null || echo "$candidate"
        return
      fi
    fi
  done
  if git rev-parse --verify HEAD >/dev/null 2>&1; then
    echo "HEAD"
  else
    echo ""
  fi
}

DIFF_BASE="$(resolve_diff_base)"

if [[ "$STACK" == "ts" ]]; then
  MUTATE_ARG=""
  if [[ "$MODE" == "diff" ]]; then
    MUTATE_ARG="$(python3 - "$DIFF_BASE" << 'PY'
import pathlib, re, subprocess, sys

base = sys.argv[1]
ranges = []
seen_files = set()

def is_prod_ts(path: str) -> bool:
    if not path.startswith("src/") or not path.endswith(".ts"):
        return False
    return not (path.endswith(".test.ts") or path.endswith(".spec.ts") or path.endswith(".d.ts"))

if base:
    cmd = ["git", "diff", "-U0", "--diff-filter=d", base, "--", "src/"]
    diff_out = subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL)
    cur_file = None
    for line in diff_out.splitlines():
        if line.startswith("+++ b/"):
            candidate = line[6:].strip()
            cur_file = candidate if is_prod_ts(candidate) else None
        elif cur_file and line.startswith("@@ "):
            m = re.search(r"\+(\d+)(?:,(\d+))?", line)
            if m:
                start = int(m.group(1))
                count = int(m.group(2)) if m.group(2) is not None else 1
                if count > 0:
                    end = start + count - 1
                    ranges.append(f"{cur_file}:{start}-{end}")
                    seen_files.add(cur_file)

untracked = subprocess.check_output(
    ["git", "ls-files", "--others", "--exclude-standard", "--", "src/"],
    text=True,
    stderr=subprocess.DEVNULL,
).splitlines()
for f in untracked:
    if is_prod_ts(f) and f not in seen_files and pathlib.Path(f).is_file():
        ranges.append(f)

print(",".join(ranges))
PY
)"
    if [[ -z "$MUTATE_ARG" ]]; then
      echo "==> No changed TypeScript production lines in diff; skipping diff-scoped mutation check."
      exit 0
    fi
    echo "==> Running diff-scoped incremental StrykerJS on: $MUTATE_ARG"
    set +e
    pnpm exec stryker run \
      --incremental \
      --concurrency "$WORKERS" \
      --mutate "$MUTATE_ARG" \
      --break "$THRESHOLD"
    STRYKER_EXIT=$?
    set -e
  else
    echo "==> Running full incremental StrykerJS scan (threshold: ${THRESHOLD}%)..."
    set +e
    pnpm exec stryker run \
      --incremental \
      --concurrency "$WORKERS" \
      --break "$THRESHOLD"
    STRYKER_EXIT=$?
    set -e
  fi

  python3 - "$THRESHOLD" "$SUMMARY_FILE" "$MODE" << 'PY'
import json, os, pathlib, sys

threshold = float(sys.argv[1])
summary_path = pathlib.Path(sys.argv[2])
mode = sys.argv[3]
report_path = pathlib.Path("reports/mutation-report.json")

if not report_path.exists():
    sys.exit(0)

data = json.loads(report_path.read_text(encoding="utf-8"))
killed = timeout = survived = nocov = 0
survivors = []

for fname, fdata in sorted(data.get("files", {}).items()):
    for m in fdata.get("mutants", []):
        st = m.get("status")
        if st == "Killed":
            killed += 1
        elif st == "Timeout":
            timeout += 1
        elif st == "Survived":
            survived += 1
            loc = m.get("location", {}).get("start", {})
            survivors.append((fname, loc.get("line", 0), m.get("mutatorName", ""), m.get("replacement", ""), "Survived"))
        elif st == "NoCoverage":
            nocov += 1
            loc = m.get("location", {}).get("start", {})
            survivors.append((fname, loc.get("line", 0), m.get("mutatorName", ""), m.get("replacement", ""), "NoCoverage"))

denom = killed + timeout + survived + nocov
score = 100.0 if denom == 0 else ((killed + timeout) / denom) * 100.0

lines = [
    f"### Mutation Testing ({mode}-scoped StrykerJS)",
    f"- **Score:** `{score:.1f}%` (threshold: `{threshold:.0f}%`)",
    f"- **Counts:** killed={killed}, timeout={timeout}, survived={survived}, no_coverage={nocov}",
]
if survivors:
    lines.append("\n#### Unkilled Mutants (Repair Targets)")
    for fname, line, mutator, repl, status in survivors[:20]:
        repl_clean = str(repl).replace("\n", " ")[:60]
        lines.append(f"- `{fname}:{line}` [{status}] `{mutator}` -> `{repl_clean}`")

md = "\n".join(lines) + "\n"
summary_path.write_text(md, encoding="utf-8")
print("\n" + md)

gh_summary = os.environ.get("GITHUB_STEP_SUMMARY")
if gh_summary:
    with open(gh_summary, "a", encoding="utf-8") as fh:
        fh.write(md)
PY

  exit "$STRYKER_EXIT"
fi

# Python: mutmut 3.x module-wildcard diff + survivor diffs + threshold gate
TARGETS=()
if [[ "$MODE" == "diff" ]]; then
  while IFS= read -r mod; do
    [[ -n "$mod" ]] && TARGETS+=("$mod")
  done < <(python3 - "$DIFF_BASE" << 'PY'
import pathlib, subprocess, sys

base = sys.argv[1]
changed = set()

if base:
    out = subprocess.check_output(
        ["git", "diff", "--name-only", "--diff-filter=d", base, "--", "src/"],
        text=True,
        stderr=subprocess.DEVNULL,
    ).splitlines()
    changed.update(out)

untracked = subprocess.check_output(
    ["git", "ls-files", "--others", "--exclude-standard", "--", "src/"],
    text=True,
    stderr=subprocess.DEVNULL,
).splitlines()
changed.update(untracked)

modules = []
for f in sorted(changed):
    p = pathlib.Path(f)
    if not p.is_file() or p.suffix != ".py" or p.name == "__init__.py":
        continue
    rel = p.relative_to("src").with_suffix("")
    mod = ".".join(rel.parts)
    modules.append(mod)

for m in modules:
    print(m)
PY
)
  if [[ ${#TARGETS[@]} -eq 0 ]]; then
    echo "==> No changed Python production modules in diff; skipping diff-scoped mutation check."
    exit 0
  fi

  PATTERNS=()
  for m in "${TARGETS[@]}"; do
    PATTERNS+=("${m}*")
  done

  echo "==> Running diff-scoped incremental mutmut 3.x on: ${PATTERNS[*]}"
  set +e
  uv run mutmut run --max-children "$WORKERS" "${PATTERNS[@]}"
  set -e
else
  echo "==> Running full incremental mutmut 3.x scan (threshold: ${THRESHOLD}%)..."
  set +e
  uv run mutmut run --max-children "$WORKERS"
  set -e
fi

python3 - "$THRESHOLD" "$SUMMARY_FILE" "$MODE" "${TARGETS[@]}" << 'PY'
import json, os, pathlib, subprocess, sys

threshold = float(sys.argv[1])
summary_path = pathlib.Path(sys.argv[2])
mode = sys.argv[3]
target_mods = sys.argv[4:]

def run_cmd(args):
    return subprocess.run(args, text=True, capture_output=True)

res = run_cmd(["uv", "run", "mutmut", "results", "--all", "true"])
if res.returncode != 0 or not res.stdout.strip():
    res = run_cmd(["uv", "run", "mutmut", "results"])

killed = timeout = survived = no_tests = 0
survivor_ids = []

for raw in res.stdout.splitlines():
    line = raw.strip()
    if ":" not in line:
        continue
    mid, status = [part.strip() for part in line.split(":", 1)]
    if mode == "diff" and target_mods:
        if not any(mid.startswith(f"{m}.") for m in target_mods):
            continue
    st = status.lower()
    if st == "killed":
        killed += 1
    elif st == "timeout":
        timeout += 1
    elif st == "survived":
        survived += 1
        survivor_ids.append((mid, "survived"))
    elif st in ("no tests", "no_tests", "not checked"):
        no_tests += 1
        survivor_ids.append((mid, "no_tests"))

if mode == "full" and (killed + timeout + survived + no_tests) == 0:
    run_cmd(["uv", "run", "mutmut", "export-cicd-stats"])
    stats_file = pathlib.Path("reports/mutants/mutmut-cicd-stats.json")
    if stats_file.exists():
        st = json.loads(stats_file.read_text(encoding="utf-8"))
        killed = int(st.get("killed", 0))
        timeout = int(st.get("timeout", 0))
        survived = int(st.get("survived", 0))
        no_tests = int(st.get("no_tests", 0))

denom = killed + timeout + survived + no_tests
score = 100.0 if denom == 0 else ((killed + timeout) / denom) * 100.0

lines = [
    f"### Mutation Testing ({mode}-scoped mutmut)",
    f"- **Score:** `{score:.1f}%` (threshold: `{threshold:.0f}%`)",
    f"- **Counts:** killed={killed}, timeout={timeout}, survived={survived}, no_tests={no_tests}",
]

if survivor_ids:
    lines.append("\n#### Unkilled Mutants (Repair Targets)")
    for mid, st in survivor_ids[:15]:
        lines.append(f"- `{mid}` (`{st}`)")
        shown = run_cmd(["uv", "run", "mutmut", "show", mid])
        if shown.returncode == 0 and shown.stdout.strip():
            lines.append("```diff")
            lines.append(shown.stdout.strip())
            lines.append("```")

md = "\n".join(lines) + "\n"
summary_path.write_text(md, encoding="utf-8")
print("\n" + md)

gh_summary = os.environ.get("GITHUB_STEP_SUMMARY")
if gh_summary:
    with open(gh_summary, "a", encoding="utf-8") as fh:
        fh.write(md)

if denom > 0 and score < threshold:
    print(f"ERROR: Mutation score {score:.1f}% is below required threshold {threshold:.0f}%.", file=sys.stderr)
    sys.exit(1)
PY
EOF
chmod +x scripts/mutate-diff.sh

# 7i. Automated Branch + Diff-Mutation + Commit + PR + GitHub Auto-Merge (`make ship`)
cat << 'EOF' > scripts/auto-ship.sh
#!/usr/bin/env bash
set -euo pipefail

MSG="${1:-}"
if [[ -z "$MSG" && -f reports/.current-spec.txt ]]; then
  SPEC_LINE="$(head -n 1 reports/.current-spec.txt | tr -d '\r' | cut -c1-65)"
  MSG="feat: ${SPEC_LINE}"
fi
MSG="${MSG:-feat: verified autopilot vertical slice}"

if [[ -z "$(git status --porcelain)" ]]; then
  echo "==> Nothing to commit; working tree is clean."
  exit 0
fi

if [[ "${MUTATE_ON_SHIP:-1}" == "1" ]]; then
  echo "==> Running diff-scoped mutation gate before shipping..."
  make mutate
fi

BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$BRANCH" == "main" || "$BRANCH" == "master" ]]; then
  SLUG="$(printf '%s' "$MSG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+|-+$//g' | cut -c1-36)"
  BRANCH="feat/${SLUG}-$(date +%m%d%H%M)"
  git checkout -b "$BRANCH"
fi

git add -A
git commit -m "$MSG"

if ! git remote get-url origin >/dev/null 2>&1; then
  echo "==> Committed locally on branch '$BRANCH' (no 'origin' remote configured yet)."
  exit 0
fi

git push -u origin "$BRANCH"

if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  PR_URL="$(gh pr view --json url -q .url 2>/dev/null || true)"
  if [[ -z "$PR_URL" ]]; then
    PR_URL="$(gh pr create --title "$MSG" --body "Automated vertical slice verified locally via \`make verify-full\` (strict types, lint, TDD coverage, anti-cheat, Semgrep SAST, clone gate, 400 LOC budget, CVE audit, and diff-scoped mutation >= 75%)." --head "$BRANCH")"
  fi
  echo "==> PR ready: $PR_URL"
  if gh pr merge "$PR_URL" --auto --squash --delete-branch 2>/dev/null; then
    echo "==> GitHub Auto-Merge armed: PR will squash-merge automatically when all 5 CI jobs turn green."
  else
    echo "==> Note: Enable 'Allow auto-merge' in GitHub Repo Settings to merge automatically once CI passes."
  fi
else
  echo "==> Pushed '$BRANCH'. Authenticate 'gh auth login' to enable automatic PR creation & auto-merge."
fi
EOF
chmod +x scripts/auto-ship.sh

# 7j. Closed-Loop Autopilot Daemon (`make autopilot [AUTO_SHIP=1]`)
cat << 'EOF' > scripts/autopilot.sh
#!/usr/bin/env bash
set -euo pipefail

INBOX="reports/inbox.diff"
OUTBOX="reports/outbox.md"
CLEAN_PATCH="reports/.clean.patch"
VERIFY_LOG="reports/last-verify.log"
AUTO_SHIP="${AUTO_SHIP:-0}"
MUTATE_ON_SHIP="${MUTATE_ON_SHIP:-1}"
ATTEMPT=0

mkdir -p reports/history
touch "$INBOX"

file_hash() {
  python3 - "$1" << 'PY'
import hashlib, pathlib, sys
p = pathlib.Path(sys.argv[1])
print(hashlib.sha256(p.read_bytes()).hexdigest() if p.exists() else "")
PY
}

extract_and_validate_diff() {
  python3 - "$1" "$2" << 'PY'
import pathlib, re, sys

raw = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n")

m = re.search(r"```(?:diff|patch)\s*\n(.*?)\n```", raw, flags=re.DOTALL | re.IGNORECASE)
if m:
    diff_text = m.group(1).strip() + "\n"
else:
    lines = raw.splitlines()
    start = next((i for i, l in enumerate(lines) if l.startswith("diff --git ") or l.startswith("--- a/")), None)
    if start is None:
        print("ERROR: No unified diff block found in reports/inbox.diff.", file=sys.stderr)
        sys.exit(2)
    extracted = []
    for l in lines[start:]:
        if l.strip() == "```":
            break
        extracted.append(l)
    diff_text = "\n".join(extracted).strip() + "\n"

PROTECTED_PREFIXES = (
    ".github/", ".semgrep/", ".githooks/", ".devcontainer/",
    "scripts/", "Makefile", ".jscpd.json", "tsconfig.json",
    "vitest.config.ts", "stryker.config.json", "eslint.config.mjs", "pyproject.toml",
)
touched = set()
for line in diff_text.splitlines():
    if line.startswith("+++ b/") or line.startswith("--- a/"):
        path = line[6:].strip()
        if path != "/dev/null":
            touched.add(path)

blocked = [p for p in sorted(touched) if p.startswith(PROTECTED_PREFIXES) or p in PROTECTED_PREFIXES]
if blocked:
    print("ERROR: Autopilot blocked patch modifying protected guardrail paths:", file=sys.stderr)
    for b in blocked:
        print(f"  - {b}", file=sys.stderr)
    sys.exit(3)

pathlib.Path(sys.argv[2]).write_text(diff_text, encoding="utf-8")
PY
}

pack_repair_outbox() {
  local reason="$1"
  {
    cat prompts/GEMINI_AUTOPILOT_CONTRACT.md
    printf '\n---\n\n## Automated Repair Cycle (Attempt #%d)\n%s\n\n' "$ATTEMPT" "$reason"
    printf '## Exact Failure Output (last 100 lines)\n```text\n'
    tail -n 100 "$VERIFY_LOG" 2>/dev/null || true
    printf '\n```\n\n'

    while IFS= read -r f; do
      if [[ -f "$f" ]]; then
        printf '### Current File: `%s`\n```text\n' "$f"
        cat "$f"
        printf '\n```\n\n'
      fi
    done < <({ git diff --name-only HEAD -- src tests CONTRACTS.md 2>/dev/null || true; git ls-files --others --exclude-standard -- src tests 2>/dev/null || true; } | sort -u)
  } > "$OUTBOX"

  ./scripts/copy-clipboard.sh "$OUTBOX"
  printf '\a'
}

LAST_HASH="$(file_hash "$INBOX")"

echo "============================================================"
echo "  AUTOPILOT ACTIVE — Watching $INBOX (AUTO_SHIP=$AUTO_SHIP)"
echo "  Workflow: Paste Gemini Neon response -> Save inbox.diff"
echo "  Press Ctrl+C to stop."
echo "============================================================"

while true; do
  sleep 1
  CUR_HASH="$(file_hash "$INBOX")"
  if [[ "$CUR_HASH" == "$LAST_HASH" ]]; then
    continue
  fi

  if [[ ! -s "$INBOX" ]]; then
    LAST_HASH="$CUR_HASH"
    continue
  fi

  ATTEMPT=$((ATTEMPT + 1))
  echo ""
  echo "==> [Attempt #${ATTEMPT}] New response detected in $INBOX..."
  cp "$INBOX" "reports/history/attempt-${ATTEMPT}.raw.txt"

  : > "$INBOX"
  LAST_HASH="$(file_hash "$INBOX")"

  if ! extract_and_validate_diff "reports/history/attempt-${ATTEMPT}.raw.txt" "$CLEAN_PATCH" > "$VERIFY_LOG" 2>&1; then
    cat "$VERIFY_LOG"
    pack_repair_outbox "The previous response was rejected before applying (missing valid unified diff or attempted to modify protected guardrail files). Emit a clean unified git diff touching only src/, tests/, and CONTRACTS.md."
    continue
  fi

  if git apply --check "$CLEAN_PATCH" >/dev/null 2>&1; then
    git apply "$CLEAN_PATCH"
  elif git apply --3way "$CLEAN_PATCH" > "$VERIFY_LOG" 2>&1; then
    echo "==> Applied patch via 3-way merge."
  else
    echo "==> Patch failed to apply cleanly."
    cat "$VERIFY_LOG"
    pack_repair_outbox "The unified git diff failed 'git apply'. Re-emit the diff using the exact current file contents below."
    continue
  fi

  echo "==> Running mechanical auto-fixers..."
  make autofix >/dev/null 2>&1 || true

  echo "==> Running fast verification gate ('make verify')..."
  if ! make verify > "$VERIFY_LOG" 2>&1; then
    echo "==> RED: Verification failed. Packing minimal repair trace into $OUTBOX..."
    tail -n 30 "$VERIFY_LOG"
    pack_repair_outbox "Verification failed after applying your patch. Emit the minimal follow-up unified git diff against the current files below so 'make verify' passes completely."
    continue
  fi

  if [[ "$AUTO_SHIP" == "1" ]]; then
    if [[ "$MUTATE_ON_SHIP" == "1" ]]; then
      echo "==> Running diff-scoped mutation gate ('make mutate') before shipping..."
      if ! make mutate > "$VERIFY_LOG" 2>&1; then
        echo "==> RED: Mutation gate failed. Packing surviving mutants into $OUTBOX..."
        tail -n 35 "$VERIFY_LOG"
        pack_repair_outbox "Diff-scoped mutation testing fell below threshold. Add targeted boundary/edge-case assertions in the tests to kill the surviving mutants listed below without disabling mutation testing."
        continue
      fi
    fi

    echo "============================================================"
    echo "  GREEN: ALL VERIFY + MUTATION GATES PASSED (Attempt #${ATTEMPT})!"
    echo "============================================================"
    git status -s
    printf '\a'
    ATTEMPT=0

    echo "==> AUTO_SHIP=1 enabled: committing, pushing, and arming GitHub Auto-Merge..."
    if ! MUTATE_ON_SHIP=0 ./scripts/auto-ship.sh; then
      echo "==> WARNING: auto-ship encountered a Git/GitHub error. Verified changes remain intact locally." >&2
    fi
  else
    echo "============================================================"
    echo "  GREEN: ALL FAST GATES PASSED (Attempt #${ATTEMPT})!"
    echo "============================================================"
    git status -s
    printf '\a'
    ATTEMPT=0
    echo "==> Run 'make ship' (runs diff-mutation + PR auto-merge) or 'make mutate' to test assertions."
  fi
done
EOF
chmod +x scripts/autopilot.sh

# 7k. HITL Anti-Delusion Telemetry Dashboard
cat << 'EOF' > scripts/telemetry.sh
#!/usr/bin/env bash
set -euo pipefail

echo "============================================================"
echo "  ENTERPRISE HITL ENGINEERING TELEMETRY (ANTI-DELUSION)     "
echo "============================================================"

SRC_LOC=0
TEST_LOC=0
MAX_LOC=0
MAX_FILE="none"
OVER_BUDGET=0

if [[ -d src ]]; then
  while IFS= read -r -d '' file; do
    lines="$(wc -l < "$file" | tr -d ' ')"
    case "$file" in
      *.test.ts|*.spec.ts|*.test.js|*.spec.js|*/test_*.py|*_test.py)
        TEST_LOC=$((TEST_LOC + lines))
        ;;
      *)
        SRC_LOC=$((SRC_LOC + lines))
        if (( lines > MAX_LOC )); then
          MAX_LOC=$lines
          MAX_FILE="$file"
        fi
        if (( lines > 400 )); then
          OVER_BUDGET=$((OVER_BUDGET + 1))
        fi
        ;;
    esac
  done < <(find src -type f \( -name '*.ts' -o -name '*.tsx' -o -name '*.js' -o -name '*.py' \) -print0)
fi

if [[ -d tests ]]; then
  while IFS= read -r -d '' file; do
    lines="$(wc -l < "$file" | tr -d ' ')"
    TEST_LOC=$((TEST_LOC + lines))
  done < <(find tests -type f \( -name '*.ts' -o -name '*.js' -o -name '*.py' \) -print0)
fi

printf "Production LOC (src/)    : %d\n" "$SRC_LOC"
printf "Test LOC                 : %d\n" "$TEST_LOC"
printf "Largest prod module      : %s (%d LOC; greenfield cap: 400)\n" "$MAX_FILE" "$MAX_LOC"
printf "Modules over 400 LOC     : %d\n" "$OVER_BUDGET"

if [[ -f reports/jscpd/jscpd-report.json ]]; then
  CLONE_PCT="$(python3 -c 'import json; d=json.load(open("reports/jscpd/jscpd-report.json")); print(d.get("statistics",{}).get("total",{}).get("percentage", "n/a"))' 2>/dev/null || echo "n/a")"
  printf "Code duplication (jscpd) : %s%% (cap: 3%%)\n" "$CLONE_PCT"
else
  printf "Code duplication (jscpd) : run 'make clones' to measure\n"
fi

if [[ -f reports/mutation-summary.md ]]; then
  MUT_LINE="$(grep -m 1 'Score:' reports/mutation-summary.md | sed 's/^- \*\*Score:\*\* //' || echo "n/a")"
  printf "Latest mutation score    : %s\n" "$MUT_LINE"
else
  printf "Latest mutation score    : run 'make mutate-full' to establish baseline\n"
fi

if git rev-parse --verify HEAD >/dev/null 2>&1; then
  COMMITS_30D="$(git rev-list --count --since='30 days ago' HEAD)"
  CHURN_STATS="$(git log --since='30 days ago' --numstat --pretty=tformat: -- src tests 2>/dev/null | awk '
    NF==3 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ { add += $1; del += $2 }
    END {
      ratio = (add > 0) ? (del / add) * 100 : 0;
      printf "+%d / -%d lines (delete/add churn ratio: %.1f%%)", add, del, ratio
    }
  ')"
  printf "Commits (last 30 days)   : %s\n" "$COMMITS_30D"
  printf "30-day code churn        : %s\n" "$CHURN_STATS"

  echo ""
  echo "Top 30-day rework hotspots (files edited most often):"
  HOTSPOTS="$(git log --since='30 days ago' --name-only --pretty=format: -- src 2>/dev/null | awk 'NF' | sort | uniq -c | sort -nr | head -n 5 || true)"
  if [[ -n "$HOTSPOTS" ]]; then
    echo "$HOTSPOTS" | sed 's/^/  /'
  else
    echo "  (no src/ commits in the last 30 days)"
  fi
else
  echo "Git telemetry            : make your first commit to start tracking 30-day churn."
fi
echo "============================================================"
EOF
chmod +x scripts/telemetry.sh

# ------------------------------------------------------------------------------
# 8. Stack-Specific Files (Makefile, CI, Configs, Starter Contract + Tests)
# ------------------------------------------------------------------------------
if [[ "$STACK" == "ts" ]]; then
  mkdir -p src

  sed -e "s/^        /${TAB}${TAB}/" -e "s/^    /${TAB}/" << 'EOF' > Makefile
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
        --quiet \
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
EOF

  cat << 'EOF' > package.json
{
  "name": "enterprise-saas",
  "version": "0.1.0",
  "private": true,
  "type": "module",
  "packageManager": "pnpm@10.0.0",
  "scripts": {
    "tdd": "vitest watch",
    "typecheck": "tsc --noEmit",
    "lint": "eslint . --max-warnings=0",
    "test": "vitest run --coverage"
  },
  "devDependencies": {
    "@eslint/js": "^9.18.0",
    "@stryker-mutator/core": "^9.0.0",
    "@stryker-mutator/vitest-runner": "^9.0.0",
    "@types/node": "^22.10.0",
    "@vitest/coverage-v8": "^3.0.0",
    "eslint": "^9.18.0",
    "typescript": "^5.7.3",
    "typescript-eslint": "^8.20.0",
    "vitest": "^3.0.0"
  }
}
EOF

  cat << 'EOF' > tsconfig.json
{
  "compilerOptions": {
    "target": "ES2022",
    "module": "NodeNext",
    "moduleResolution": "NodeNext",
    "noEmit": true,
    "strict": true,
    "noUncheckedIndexedAccess": true,
    "exactOptionalPropertyTypes": true,
    "noImplicitOverride": true,
    "noPropertyAccessFromIndexSignature": true,
    "noFallthroughCasesInSwitch": true,
    "isolatedModules": true,
    "forceConsistentCasingInFileNames": true,
    "skipLibCheck": true
  },
  "include": ["src/**/*.ts"]
}
EOF

  cat << 'EOF' > vitest.config.ts
import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    coverage: {
      provider: "v8",
      include: ["src/**/*.ts"],
      exclude: ["src/**/*.test.ts", "src/**/*.spec.ts"],
      thresholds: {
        lines: 85,
        branches: 80,
        functions: 85
      }
    }
  }
});
EOF

  cat << 'EOF' > stryker.config.json
{
  "$schema": "./node_modules/@stryker-mutator/core/schema/stryker-schema.json",
  "testRunner": "vitest",
  "coverageAnalysis": "perTest",
  "incremental": true,
  "incrementalFile": "reports/stryker-incremental.json",
  "mutate": [
    "src/**/*.ts",
    "!src/**/*.test.ts",
    "!src/**/*.spec.ts",
    "!src/**/*.d.ts"
  ],
  "reporters": ["clear-text", "progress", "json"],
  "jsonReporter": {
    "fileName": "reports/mutation-report.json"
  },
  "thresholds": {
    "high": 85,
    "low": 75,
    "break": 75
  },
  "concurrency": 4,
  "timeoutMS": 15000,
  "ignoreStatic": true
}
EOF

  cat << 'EOF' > eslint.config.mjs
import js from "@eslint/js";
import tseslint from "typescript-eslint";

export default tseslint.config(
  {
    ignores: [
      "dist/**",
      "coverage/**",
      "reports/**",
      "scripts/**",
      "node_modules/**",
      "*.config.mjs",
      "*.config.ts"
    ]
  },
  js.configs.recommended,
  ...tseslint.configs.strict
);
EOF

  cat << 'EOF' > src/health.ts
export interface HealthStatus {
  readonly status: "ok";
  readonly service: string;
  readonly timestamp: string;
}

export function checkHealth(service: string, now: Date = new Date()): HealthStatus {
  const normalized = service.trim();
  if (normalized.length === 0) {
    throw new Error("Service name must be non-empty");
  }

  return {
    status: "ok",
    service: normalized,
    timestamp: now.toISOString(),
  };
}
EOF

  cat << 'EOF' > src/health.test.ts
import { describe, expect, it } from "vitest";
import { checkHealth } from "./health.js";

describe("checkHealth contract", () => {
  it("returns normalized ok payload for a valid service name", () => {
    const fixedDate = new Date("2026-01-01T00:00:00.000Z");
    expect(checkHealth("  billing-api  ", fixedDate)).toEqual({
      status: "ok",
      service: "billing-api",
      timestamp: "2026-01-01T00:00:00.000Z",
    });
  });

  it("uses current timestamp when now is omitted", () => {
    const result = checkHealth("auth-api");
    expect(result.status).toBe("ok");
    expect(result.service).toBe("auth-api");
    expect(Number.isNaN(Date.parse(result.timestamp))).toBe(false);
  });

  it("rejects empty or whitespace-only service names", () => {
    expect(() => checkHealth("")).toThrow("Service name must be non-empty");
    expect(() => checkHealth("   ")).toThrow("Service name must be non-empty");
  });
});
EOF

  cat << 'EOF' > .github/workflows/ci.yml
name: Enterprise Verification Pipeline

on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
  schedule:
    - cron: "0 3 * * 1"
  workflow_dispatch:

permissions:
  contents: read
  security-events: write

concurrency:
  group: ${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true

jobs:
  typecheck-and-test:
    name: Typecheck, Lint, TDD & Greenfield Size Gate
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - uses: pnpm/action-setup@v4
        with:
          version: 10

      - uses: actions/setup-node@v4
        with:
          node-version: 22
          cache: pnpm

      - run: pnpm install --frozen-lockfile
      - run: make typecheck
      - run: make lint
      - run: make test
      - run: make anti-cheat
      - run: make size-check

  mutation-diff:
    name: Diff-Scoped Mutation Gate (StrykerJS)
    if: github.event_name == 'pull_request'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0

      - uses: pnpm/action-setup@v4
        with:
          version: 10

      - uses: actions/setup-node@v4
        with:
          node-version: 22
          cache: pnpm

      - run: pnpm install --frozen-lockfile

      - name: Restore Stryker incremental cache
        uses: actions/cache@v4
        with:
          path: reports/stryker-incremental.json
          key: stryker-${{ runner.os }}-${{ github.ref_name }}-${{ github.sha }}
          restore-keys: |
            stryker-${{ runner.os }}-${{ github.ref_name }}-
            stryker-${{ runner.os }}-main-

      - name: Run diff-scoped incremental mutation gate (>=75%)
        run: make mutate

      - name: Upload mutation report artifact
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: stryker-mutation-report
          path: |
            reports/mutation-summary.md
            reports/mutation-report.json
          if-no-files-found: ignore

  mutation-weekly:
    name: Weekly Full Mutation Audit (StrykerJS)
    if: github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - uses: pnpm/action-setup@v4
        with:
          version: 10

      - uses: actions/setup-node@v4
        with:
          node-version: 22
          cache: pnpm

      - run: pnpm install --frozen-lockfile

      - uses: actions/cache@v4
        with:
          path: reports/stryker-incremental.json
          key: stryker-${{ runner.os }}-main-${{ github.sha }}
          restore-keys: |
            stryker-${{ runner.os }}-main-

      - run: make mutate-full

  semgrep-sast:
    name: Semgrep SAST (XSS & Log Injection)
    runs-on: ubuntu-latest
    container:
      image: semgrep/semgrep:latest
    env:
      SEMGREP_SEND_METRICS: "off"
    steps:
      - uses: actions/checkout@v4

      - name: Run Semgrep with custom XSS & log-injection invariants
        run: |
          semgrep scan \
            --config .semgrep/enterprise-invariants.yml \
            --config p/owasp-top-ten \
            --config p/xss \
            --config p/typescript \
            --severity ERROR \
            --sarif --output semgrep.sarif \
            --error \
            src/

      - name: Upload SARIF to GitHub Code Scanning
        if: always()
        uses: github/codeql-action/upload-sarif@v3
        with:
          sarif_file: semgrep.sarif

  code-clones:
    name: Clone Detection Gate (jscpd)
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Check for 5+ line code clones (>3% fails)
        uses: kucherenko/jscpd@v5
        with:
          path: src/
          config: .jscpd.json
          upload-sarif: true

  dependency-audit:
    name: Dependency Vulnerability Audit
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - uses: pnpm/action-setup@v4
        with:
          version: 10

      - uses: actions/setup-node@v4
        with:
          node-version: 22
          cache: pnpm

      - run: pnpm install --frozen-lockfile
      - run: make audit
EOF

else
  # ----------------------------------------------------------------------------
  # Python Stack (uv + mypy --strict + ruff + pytest + mutmut 3.x + pip-audit)
  # ----------------------------------------------------------------------------
  mkdir -p src/app tests

  sed -e "s/^        /${TAB}${TAB}/" -e "s/^    /${TAB}/" << 'EOF' > Makefile
.PHONY: tdd autofix typecheck lint test anti-cheat sast clones size-check audit mutate mutate-full verify verify-full hooks feature autopilot ship undo pack pack-fix apply telemetry

tdd:
    uv run pytest-watcher .

autofix:
    uv run ruff check --fix src/ tests/ || true
    uv run ruff format src/ tests/ || true

typecheck:
    uv run mypy --strict src/

lint:
    uv run ruff check --select E,F,I,B,S,UP src/ tests/

test:
    uv run pytest --cov=src --cov-branch --cov-fail-under=85

anti-cheat:
    ./scripts/check-ai-cheats.sh

sast:
    SEMGREP_SEND_METRICS=off semgrep scan \
        --config .semgrep/enterprise-invariants.yml \
        --config p/owasp-top-ten \
        --config p/xss \
        --config p/python \
        --severity ERROR \
        --error \
        --quiet \
        src/

clones:
    npx --yes jscpd --config .jscpd.json src/

size-check:
    ./scripts/check-module-size.sh

audit:
    uv run pip-audit --strict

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
EOF

  cat << 'EOF' > pyproject.toml
[project]
name = "enterprise-saas"
version = "0.1.0"
requires-python = ">=3.12"
dependencies = []

[dependency-groups]
dev = [
  "mutmut>=3.3.0",
  "mypy>=1.14.0",
  "pip-audit>=2.7.3",
  "pytest>=8.3.0",
  "pytest-cov>=6.0.0",
  "pytest-watcher>=0.4.3",
  "ruff>=0.9.0",
]

[tool.pytest.ini_options]
pythonpath = ["src"]
testpaths = ["tests"]

[tool.ruff.lint.per-file-ignores]
"tests/**/*.py" = ["S101"]

[tool.mutmut]
source_paths = ["src/"]
pytest_add_cli_args_test_selection = ["tests/"]
mutants_dir = "reports/mutants"
mutate_only_covered_lines = true
max_stack_depth = 8
do_not_mutate_patterns = [
  'logger\.\w+',
  'logging\.\w+',
]
EOF

  cat << 'EOF' > src/app/__init__.py
"""Enterprise SaaS application package."""
EOF

  cat << 'EOF' > src/app/health.py
from dataclasses import dataclass
from datetime import UTC, datetime


@dataclass(frozen=True, slots=True)
class HealthStatus:
    status: str
    service: str
    timestamp: str


def check_health(service: str, now: datetime | None = None) -> HealthStatus:
    normalized = service.strip()
    if not normalized:
        raise ValueError("Service name must be non-empty")

    current_time = now if now is not None else datetime.now(UTC)
    return HealthStatus(
        status="ok",
        service=normalized,
        timestamp=current_time.isoformat(),
    )
EOF

  cat << 'EOF' > tests/test_health.py
from datetime import UTC, datetime

import pytest

from app.health import HealthStatus, check_health


def test_check_health_returns_normalized_payload() -> None:
    fixed = datetime(2026, 1, 1, 0, 0, 0, tzinfo=UTC)
    assert check_health("  billing-api  ", fixed) == HealthStatus(
        status="ok",
        service="billing-api",
        timestamp="2026-01-01T00:00:00+00:00",
    )


def test_check_health_defaults_timestamp() -> None:
    result = check_health("auth-api")
    assert result.status == "ok"
    assert result.service == "auth-api"
    assert datetime.fromisoformat(result.timestamp)


def test_check_health_rejects_blank_service() -> None:
    with pytest.raises(ValueError, match="Service name must be non-empty"):
        check_health("")
    with pytest.raises(ValueError, match="Service name must be non-empty"):
        check_health("   ")
EOF

  cat << 'EOF' > .github/workflows/ci.yml
name: Enterprise Verification Pipeline

on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
  schedule:
    - cron: "0 3 * * 1"
  workflow_dispatch:

permissions:
  contents: read
  security-events: write

concurrency:
  group: ${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true

jobs:
  typecheck-and-test:
    name: Typecheck, Lint, TDD & Greenfield Size Gate
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - uses: astral-sh/setup-uv@v5
        with:
          enable-cache: true

      - run: uv sync --locked
      - run: make typecheck
      - run: make lint
      - run: make test
      - run: make anti-cheat
      - run: make size-check

  mutation-diff:
    name: Diff-Scoped Mutation Gate (mutmut 3.x)
    if: github.event_name == 'pull_request'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0

      - uses: astral-sh/setup-uv@v5
        with:
          enable-cache: true

      - run: uv sync --locked

      - name: Restore mutmut incremental cache
        uses: actions/cache@v4
        with:
          path: reports/mutants
          key: mutmut-${{ runner.os }}-${{ github.ref_name }}-${{ github.sha }}
          restore-keys: |
            mutmut-${{ runner.os }}-${{ github.ref_name }}-
            mutmut-${{ runner.os }}-main-

      - name: Run diff-scoped incremental mutation gate (>=75%)
        run: make mutate

      - name: Upload mutation summary artifact
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: mutmut-mutation-report
          path: reports/mutation-summary.md
          if-no-files-found: ignore

  mutation-weekly:
    name: Weekly Full Mutation Audit (mutmut 3.x)
    if: github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - uses: astral-sh/setup-uv@v5
        with:
          enable-cache: true

      - run: uv sync --locked

      - uses: actions/cache@v4
        with:
          path: reports/mutants
          key: mutmut-${{ runner.os }}-main-${{ github.sha }}
          restore-keys: |
            mutmut-${{ runner.os }}-main-

      - run: make mutate-full

  semgrep-sast:
    name: Semgrep SAST (XSS & Log Injection)
    runs-on: ubuntu-latest
    container:
      image: semgrep/semgrep:latest
    env:
      SEMGREP_SEND_METRICS: "off"
    steps:
      - uses: actions/checkout@v4

      - name: Run Semgrep with custom XSS & log-injection invariants
        run: |
          semgrep scan \
            --config .semgrep/enterprise-invariants.yml \
            --config p/owasp-top-ten \
            --config p/xss \
            --config p/python \
            --severity ERROR \
            --sarif --output semgrep.sarif \
            --error \
            src/

      - name: Upload SARIF to GitHub Code Scanning
        if: always()
        uses: github/codeql-action/upload-sarif@v3
        with:
          sarif_file: semgrep.sarif

  code-clones:
    name: Clone Detection Gate (jscpd)
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Check for 5+ line code clones (>3% fails)
        uses: kucherenko/jscpd@v5
        with:
          path: src/
          config: .jscpd.json
          upload-sarif: true

  dependency-audit:
    name: Dependency Vulnerability Audit
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - uses: astral-sh/setup-uv@v5
        with:
          enable-cache: true

      - run: uv sync --locked
      - run: make audit
EOF
fi

echo ""
echo "==> Unified 3-tool enterprise autopilot blueprint initialized ($STACK)."
echo "Quick start:"
if [[ "$STACK" == "ts" ]]; then
  echo "  1. pnpm install && make verify && make mutate-full"
else
  echo "  1. uv sync && make verify && make mutate-full"
fi
echo "  2. git add . && git commit -m 'chore: initialize 3-tool enterprise autopilot stack'"
echo "  3. Terminal 1 : make autopilot AUTO_SHIP=1"
echo "  4. Editor Tab : Pin reports/inbox.diff"
echo "  5. Terminal 2 : make feature SPEC=\"Your 3-line acceptance spec\""