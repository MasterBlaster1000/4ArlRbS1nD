#!/usr/bin/env bash
set -euo pipefail

FILE="${1:-}"
if [[ -z "$FILE" \vert{}\vert{} ! -f "$FILE" ]]; then
  echo "Usage: $0 <file>" >&2
  exit 1
fi

COPIED=false

if command -v pbcopy >/dev/null 2>&1; then
  pbcopy < "$FILE" && COPIED=true
elif command -v wl-copy >/dev/null 2>&1; then
  wl-copy < "$FILE" && COPIED=true
elif command -v xclip >/dev/null 2>&1; then
  xclip -selection clipboard < "$FILE" && COPIED=true
elif command -v clip.exe >/dev/null 2>&1; then
  clip.exe < "$FILE" && COPIED=true
fi

if [[ "$COPIED" == false && -w /dev/tty ]]; then
  SIZE="$(wc -c < "$FILE" | tr -d ' ')"
  if (( SIZE <= 65000 )); then
    python3 - "$FILE" << 'PY' > /dev/tty 2>/dev/null && COPIED=true || true
import base64, sys
payload = open(sys.argv[1], "rb").read()
encoded = base64.b64encode(payload).decode("ascii")
sys.stdout.write(f"\033]52;c;{encoded}\a")
sys.stdout.flush()
PY
  fi
fi

if [[ "$COPIED" == true ]]; then
  echo "==> Copied $FILE to clipboard. Switch to Gemini Neon and press Ctrl+V."
else
  echo "==> Ready at $FILE (open and copy into Gemini Neon)."
fi
