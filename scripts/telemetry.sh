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
