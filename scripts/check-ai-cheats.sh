#!/usr/bin/env bash
set -euo pipefail

python3 - << 'PY'
import pathlib, re, sys

PATTERNS = [
    ("TS suppression", re.compile(r"@ts-(ignore|expect-error|nocheck)")),
    ("TS any escape", re.compile(r"(:\s*any\b|\bas\s+any\b)")),
    ("ESLint disable", re.compile(r"eslint-disable")),
    ("Semgrep bypass", re.compile(r"nosemgrep")),
    ("Mutation bypass (Stryker)", re.compile(r"Stryker\s+disable")),
    ("Mutation bypass (mutmut)", re.compile(r"#\s*pragma:\s*no\s+mutate\b")),
    ("Python type/lint bypass", re.compile(r"#\s*(type:\s*ignore|noqa|nosec)\b")),
    ("Skipped or focused test", re.compile(r"\b(it|test|describe)\.(skip|only)\s*\(|\bx(it|test|describe)\s*\(|pytest\.mark\.(skip|xfail)")),
]

roots = [p for p in (pathlib.Path("src"), pathlib.Path("tests")) if p.exists()]
violations = []

for root in roots:
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.suffix not in {".ts", ".tsx", ".js", ".py"}:
            continue
        for lineno, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            if "HITL-APPROVED:" in line:
                continue
            for label, rx in PATTERNS:
                if rx.search(line):
                    violations.append(f"{path}:{lineno}: [{label}] {line.strip()}")

if violations:
    print("ERROR: Anti-cheat gate blocked AI guardrail suppressions:", file=sys.stderr)
    for v in violations:
        print(f"  - {v}", file=sys.stderr)
    print("Fix the underlying issue instead of silencing checks (or annotate genuinely required exceptions with HITL-APPROVED:).", file=sys.stderr)
    sys.exit(1)

print("Anti-cheat gate passed (zero guardrail suppressions or skipped tests).")
PY
