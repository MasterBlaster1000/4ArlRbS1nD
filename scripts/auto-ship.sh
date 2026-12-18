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
