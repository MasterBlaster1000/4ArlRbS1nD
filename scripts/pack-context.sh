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
