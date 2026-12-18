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
