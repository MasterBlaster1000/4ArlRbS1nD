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
done < <(find src -type f \( -name '*.ts' -o -name '*.tsx' -o -name '*.js' -o -name '*.py' \) -print0)

if (( VIOLATIONS > 0 )); then
  echo "Module size gate failed (${VIOLATIONS} file(s) over${MAX_LOC} LOC)." >&2
  exit 1
fi

echo "Module size gate passed (all production modules <= ${MAX_LOC} LOC)."
