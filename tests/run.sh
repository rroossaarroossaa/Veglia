#!/bin/sh
# Compiles the rules with tests/main.swift and runs them against a fake battery and a fake
# Telegram on this Mac. Changes no settings and sends nothing outside.
set -e
HERE="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; PORT="${PORT:-8947}"
python3 "$HERE/tests/fake_telegram.py" "$PORT" > "$TMP/got.txt" & SERVER=$!
trap 'kill $SERVER 2>/dev/null; rm -rf "$TMP"' EXIT
mkdir "$TMP/src"; cp "$HERE"/Sources/*.swift "$TMP/src/"; rm "$TMP/src/main.swift"
swiftc -DTESTING "$HERE/tests/main.swift" "$TMP"/src/*.swift -o "$TMP/t"
FAKE_PORT="$PORT" "$TMP/t"
cat "$TMP/got.txt"
