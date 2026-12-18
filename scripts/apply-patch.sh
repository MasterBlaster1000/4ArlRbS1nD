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
