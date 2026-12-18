#!/bin/bash
# Every test, without touching your speakers, Music or Stream Deck: builds the helpers into a temporary folder, runs their
# rule checks and the In Step play-through (with a stand-in for Music), and the plugin's tests (stand-ins for Music and
# Stream Deck). Used by CI too.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
echo "== build"
for h in InStep DeskSound volume PlaylistArt; do xcrun swiftc -O "helpers/$h.swift" -o "$T/$h"; echo "ok    $h"; done
echo "== In Step: rules";        "$T/InStep" --check
echo "== In Step: play-through"; mkdir "$T/data"; MUSICANDSOUND_DIR="$T/data" "$T/InStep" --sim 2>/dev/null
echo "== Desk Sound: rules";     "$T/DeskSound" --check
echo "== plugin"
for f in plugin/*.sdPlugin/bin/*.js; do node --check "$f"; done
node --test tests/plugin.test.js
for f in plugin/*.sdPlugin/manifest.json plugin/*.sdPlugin/layouts/*.json config.example.json; do /usr/bin/python3 -m json.tool "$f" >/dev/null; done
echo "== all passed"
