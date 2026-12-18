# 1. Remove duplicate 'version: 10' from all 4 jobs in .github/workflows/ci.yml
python3 - << 'PY'
import pathlib, re
p = pathlib.Path(".github/workflows/ci.yml")
text = p.read_text(encoding="utf-8")
updated, count = re.subn(
    r"(- uses: pnpm/action-setup@v4)\n[ \t]+with:\n[ \t]+version:[ \t]+[^\n]+",
    r"\1",
    text,
)
assert count > 0, "Pattern not found in .github/workflows/ci.yml"
p.write_text(updated, encoding="utf-8")
print(f"Removed duplicate pnpm version in {count} CI jobs.")
PY

# 2. Match package.json's packageManager to your exact Codespaces pnpm version
PNPM_VER="$(pnpm --version)"
python3 - "$PNPM_VER" << 'PY'
import json, pathlib, sys
p = pathlib.Path("package.json")
d = json.loads(p.read_text(encoding="utf-8"))
d["packageManager"] = f"pnpm@{sys.argv[1]}"
p.write_text(json.dumps(d, indent=2) + "\n", encoding="utf-8")
print(f"Pinned packageManager to pnpm@{sys.argv[1]}")
PY

# 3. Commit and push to re-trigger the PR checks (and auto-merge once green)
git add .github/workflows/ci.yml package.json
git commit -m "fix(ci): use packageManager from package.json as single pnpm version source"
git push