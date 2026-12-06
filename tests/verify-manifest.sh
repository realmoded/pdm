#!/usr/bin/env bash
# Checks the SHA-256 of every file a Windows test run listed in its manifest
# (tests/work/manifest.txt) against the test server, for Windows versions that
# have no SHA-256 tool of their own (XP).
#
# Usage: tests/verify-manifest.sh MANIFEST [BASE_URL]
#   BASE_URL defaults to http://127.0.0.1:8099; the test server must be running.

set -u
MANIFEST=${1:?usage: verify-manifest.sh MANIFEST [BASE_URL]}
B=${2:-http://127.0.0.1:8099}
DIR=$(dirname "$MANIFEST")
sha_of() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

# Windows writes the manifest as UTF-16; convert it to UTF-8 first.
read_manifest() {
    if [ "$(head -c 2 "$MANIFEST" | od -An -tx1 | tr -d ' ')" = fffe ]; then
        iconv -f UTF-16 -t UTF-8 "$MANIFEST"
    else
        cat "$MANIFEST"
    fi
}

good=0; bad=0
while IFS='|' read -r rel size; do
    rel=${rel%$'\r'}; size=${size%$'\r'}
    [ -z "$rel" ] && continue
    f="$DIR/${rel//\\//}"
    want=$(curl -s "$B/sha/$size")
    if [ -f "$f" ] && [ "$(sha_of "$f")" = "$want" ]; then
        good=$((good + 1)); echo "OK    $rel"
    else
        bad=$((bad + 1)); echo "BAD   $rel"
    fi
done < <(read_manifest)
echo "$good OK, $bad bad."
[ "$bad" = 0 ]
