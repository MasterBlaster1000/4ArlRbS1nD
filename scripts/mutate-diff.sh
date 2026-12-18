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
