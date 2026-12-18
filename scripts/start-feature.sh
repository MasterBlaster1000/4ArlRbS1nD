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
