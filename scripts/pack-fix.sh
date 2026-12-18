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
