#!/usr/bin/env bash
set -euo pipefail

REPO=""
BRANCH="main"
STACK=""
REVIEWS=0
SKIP_PUSH=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)
      REPO="${2:-}"
      shift 2
      ;;
    --branch)
      BRANCH="${2:-}"
      shift 2
      ;;
    --stack)
      STACK="${2:-}"
      shift 2
      ;;
    --reviews)
      REVIEWS="${2:-0}"
      shift 2
      ;;
    --no-push)
      SKIP_PUSH=true
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--repo owner/name] [--branch main] [--stack ts|py] [--reviews 0] [--no-push]"
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      echo "Usage: $0 [--repo owner/name] [--branch main] [--stack ts|py] [--reviews 0] [--no-push]" >&2
      exit 1
      ;;
  esac
done

# ------------------------------------------------------------------------------
# 1. Preflight Checks (gh CLI, auth, repo, stack, admin permission)
# ------------------------------------------------------------------------------
if ! command -v gh >/dev/null 2>&1; then
  echo "Error: GitHub CLI (gh) is required." >&2
  exit 1
fi

if ! gh auth status >/dev/null 2>&1; then
  echo "Error: Not authenticated. Run 'gh auth login' first." >&2
  exit 1
fi

if [[ -z "$REPO" ]]; then
  REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null || true)"
  if [[ -z "$REPO" ]]; then
    echo "Error: Could not detect GitHub repository. Pass --repo owner/name or push a remote first." >&2
    exit 1
  fi
fi

if [[ -z "$STACK" ]]; then
  if [[ -f "package.json" ]]; then
    STACK="ts"
  elif [[ -f "pyproject.toml" ]]; then
    STACK="py"
  else
    echo "Error: Could not detect stack (no package.json or pyproject.toml). Pass --stack ts or --stack py." >&2
    exit 1
  fi
fi

if [[ "$STACK" != "ts" && "$STACK" != "py" ]]; then
  echo "Error: --stack must be 'ts' or 'py' (got '$STACK')." >&2
  exit 1
fi

IS_ADMIN="$(gh api "repos/${REPO}" --jq '.permissions.admin' 2>/dev/null || echo "false")"
if [[ "$IS_ADMIN" != "true" ]]; then
  echo "Error: You need admin permission on '${REPO}' to configure branch protection and security settings." >&2
  exit 1
fi

IS_PRIVATE="$(gh api "repos/${REPO}" --jq '.private')"
echo "==> Configuring GitHub Governance for ${REPO} (branch: ${BRANCH}, stack: ${STACK}, private: ${IS_PRIVATE}, reviews: ${REVIEWS})"

# ------------------------------------------------------------------------------
# 2. Write Dependabot Version Updates (.github/dependabot.yml)
#    Uses native 'npm' (pnpm) or 'uv' ecosystem + 7-day supply-chain cooldown
# ------------------------------------------------------------------------------
mkdir -p .github/workflows

if [[ "$STACK" == "ts" ]]; then
  DEP_ECOSYSTEM="npm"
  MUTATION_CHECK="Diff-Scoped Mutation Gate (StrykerJS)"
else
  DEP_ECOSYSTEM="uv"
  MUTATION_CHECK="Diff-Scoped Mutation Gate (mutmut 3.x)"
fi

cat << EOF > .github/dependabot.yml
version: 2
updates:
  - package-ecosystem: "${DEP_ECOSYSTEM}"
    directory: "/"
    schedule:
      interval: "weekly"
      day: "monday"
      time: "05:00"
      timezone: "UTC"
    cooldown:
      default-days: 7
    open-pull-requests-limit: 5
    commit-message:
      prefix: "chore(deps)"
    groups:
      minor-and-patch:
        update-types:
          - "minor"
          - "patch"

  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
      day: "monday"
      time: "05:00"
      timezone: "UTC"
    cooldown:
      default-days: 7
    open-pull-requests-limit: 5
    commit-message:
      prefix: "chore(ci)"
    groups:
      actions-minor-and-patch:
        update-types:
          - "minor"
          - "patch"
EOF

# ------------------------------------------------------------------------------
# 3. Write Safe Dependabot Auto-Merge Workflow (Minor & Patch Only)
#    Arms auto-merge via pull_request_target without checking out PR code;
#    GitHub only merges once all 5 required CI checks pass.
# ------------------------------------------------------------------------------
cat << 'EOF' > .github/workflows/dependabot-auto-merge.yml
name: Dependabot Auto-Merge (Minor & Patch)

on:
  pull_request_target:
    branches: [main]

permissions:
  contents: write
  pull-requests: write

jobs:
  auto-merge:
    runs-on: ubuntu-latest
    if: github.actor == 'dependabot[bot]'
    steps:
      - name: Fetch Dependabot metadata
        id: metadata
        uses: dependabot/fetch-metadata@v2
        with:
          github-token: "${{ secrets.GITHUB_TOKEN }}"

      - name: Arm auto-merge for non-major updates
        if: >-
          steps.metadata.outputs.update-type == 'version-update:semver-patch' ||
          steps.metadata.outputs.update-type == 'version-update:semver-minor'
        env:
          PR_URL: ${{ github.event.pull_request.html_url }}
          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
        run: gh pr merge --auto --squash "$PR_URL"
EOF

# Bootstrap Dependabot files onto default branch BEFORE enforce_admins locks direct pushes
if [[ "$SKIP_PUSH" == false ]] && [[ -n "$(git status --porcelain .github/dependabot.yml .github/workflows/dependabot-auto-merge.yml)" ]]; then
  CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
  if [[ "$CURRENT_BRANCH" == "$BRANCH" ]]; then
    echo "==> Committing Dependabot config to '${BRANCH}' before locking branch protection..."
    git add .github/dependabot.yml .github/workflows/dependabot-auto-merge.yml
    git commit -m "chore(security): add Dependabot auto-updates and safe patch/minor auto-merge"
    if ! git push origin "$BRANCH"; then
      echo "==> Note: Direct push to '${BRANCH}' blocked (likely already protected). Open a PR for .github/dependabot.yml and .github/workflows/dependabot-auto-merge.yml." >&2
    fi
  else
    echo "==> Note: Currently on branch '${CURRENT_BRANCH}'. Commit and merge .github/dependabot.yml + dependabot-auto-merge.yml into '${BRANCH}'."
  fi
fi

# ------------------------------------------------------------------------------
# 4. Enable Auto-Merge, Squash-Only Linear History & Auto-Delete Head Branches
# ------------------------------------------------------------------------------
echo "==> Enabling Allow Auto-Merge, squash-only merges, and auto-delete branches..."
gh api --method PATCH "repos/${REPO}" \
  -H "Accept: application/vnd.github+json" \
  --input - >/dev/null << 'JSON'
{
  "allow_auto_merge": true,
  "allow_squash_merge": true,
  "allow_merge_commit": false,
  "allow_rebase_merge": false,
  "delete_branch_on_merge": true,
  "allow_update_branch": true,
  "squash_merge_commit_title": "PR_TITLE",
  "squash_merge_commit_message": "PR_BODY"
}
JSON

# Least-privilege default GITHUB_TOKEN permissions for Actions workflows
echo "==> Setting GitHub Actions default workflow token permissions to read-only..."
gh api --method PUT "repos/${REPO}/actions/permissions/workflow" \
  -H "Accept: application/vnd.github+json" \
  --input - >/dev/null << 'JSON'
{
  "default_workflow_permissions": "read",
  "can_approve_pull_request_reviews": false
}
JSON

# ------------------------------------------------------------------------------
# 5. Enable Dependabot Alerts, Security Updates & Secret Scanning Push Protection
# ------------------------------------------------------------------------------
echo "==> Enabling Dependabot vulnerability alerts and automated security fixes..."
gh api --method PUT "repos/${REPO}/vulnerability-alerts" \
  -H "Accept: application/vnd.github+json" >/dev/null
gh api --method PUT "repos/${REPO}/automated-security-fixes" \
  -H "Accept: application/vnd.github+json" >/dev/null

echo "==> Enabling Secret Scanning and Push Protection..."
SEC_STATUS="enabled"
if ! gh api --method PATCH "repos/${REPO}" \
  -H "Accept: application/vnd.github+json" \
  --input - >/dev/null 2>reports/.sec-err.log << 'JSON'
{
  "security_and_analysis": {
    "secret_scanning": { "status": "enabled" },
    "secret_scanning_push_protection": { "status": "enabled" },
    "dependabot_security_updates": { "status": "enabled" }
  }
}
JSON
then
  SEC_STATUS="plan-restricted"
  echo "WARNING: Secret Scanning Push Protection API returned an error:" >&2
  cat reports/.sec-err.log >&2
  if [[ "$IS_PRIVATE" == "true" ]]; then
    echo "         On private repositories, Secret Scanning Push Protection requires GitHub Secret Protection (or GHAS)." >&2
    echo "         Dependabot alerts & automated security fixes were still enabled above." >&2
  fi
fi
rm -f reports/.sec-err.log

# ------------------------------------------------------------------------------
# 6. Lock Branch Protection on 'main' (All 5 PR CI Checks + Zero Admin Bypass)
# ------------------------------------------------------------------------------
echo "==> Locking Branch Protection on '${BRANCH}' requiring all 5 PR CI checks..."
if ! git ls-remote --exit-code --heads origin "$BRANCH" >/dev/null 2>&1; then
  echo "Error: Remote branch 'origin/${BRANCH}' does not exist yet. Push '${BRANCH}' first and re-run." >&2
  exit 1
fi

python3 - "$MUTATION_CHECK" "$REVIEWS" << 'PY' | gh api --method PUT "repos/${REPO}/branches/${BRANCH}/protection" -H "Accept: application/vnd.github+json" --input - >/dev/null
import json, sys

mutation_check = sys.argv[1]
reviews = int(sys.argv[2])

payload = {
    "required_status_checks": {
        "strict": True,
        "checks": [
            {"context": "Typecheck, Lint, TDD & Greenfield Size Gate"},
            {"context": mutation_check},
            {"context": "Semgrep SAST (XSS & Log Injection)"},
            {"context": "Clone Detection Gate (jscpd)"},
            {"context": "Dependency Vulnerability Audit"},
        ],
    },
    "enforce_admins": True,
    "required_pull_request_reviews": {
        "dismiss_stale_reviews": True,
        "require_code_owner_reviews": False,
        "required_approving_review_count": reviews,
        "require_last_push_approval": False,
    },
    "restrictions": None,
    "required_linear_history": True,
    "allow_force_pushes": False,
    "allow_deletions": False,
    "block_creations": False,
    "required_conversation_resolution": True,
    "lock_branch": False,
    "allow_fork_syncing": True,
}
print(json.dumps(payload))
PY

# ------------------------------------------------------------------------------
# 7. Read-Back Verification Summary
# ------------------------------------------------------------------------------
echo ""
echo "============================================================"
echo "  GITHUB GOVERNANCE VERIFIED: ${REPO} (${BRANCH})"
echo "============================================================"
gh api "repos/${REPO}" --jq '"Allow Auto-Merge         : \(.allow_auto_merge)\nDelete Branch on Merge   : \(.delete_branch_on_merge)\nSquash Merge Only        : \(.allow_squash_merge) (merge=\(.allow_merge_commit), rebase=\(.allow_rebase_merge))\nSecret Scanning          : \(.security_and_analysis.secret_scanning.status // "unavailable")\nPush Protection          : \(.security_and_analysis.secret_scanning_push_protection.status // "unavailable")\nDependabot Security Fix  : \(.security_and_analysis.dependabot_security_updates.status // "enabled")"'
gh api "repos/${REPO}/branches/${BRANCH}/protection" --jq '"Enforce Admins (No Bypass): \(.enforce_admins.enabled)\nUp-To-Date Strict Checks : \(.required_status_checks.strict)\nRequired PR Approvals    : \(.required_pull_request_reviews.required_approving_review_count)\nLinear History Required  : \(.required_linear_history.enabled)\nRequired Status Checks   :\n" + (.required_status_checks.checks | map("  - " + .context) | join("\n"))'
echo "============================================================"
if [[ "$SEC_STATUS" == "plan-restricted" ]]; then
  echo "Action needed: Enable GitHub Secret Protection (or GHAS) for private-repo push protection."
fi