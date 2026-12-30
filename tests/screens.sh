#!/bin/bash
# Renders every screen of the real app to PNGs, light and dark, without showing a window. Usage: tests/screens.sh OUTPUT_FOLDER
# Uses made-up calls and memory, never yours.
set -e; mkdir -p "$1"; out=$(cd "$1" && pwd); cd "$(dirname "$0")/.."; D="$HOME/Library/Application Support/Anruf"; PIDS=()
for mode in light dark; do
  s=$(mktemp -d)
  for n in models venv; do ln -s "$D/$n" $s/$n; done
  ANRUF_HOME=$s PYTHONDONTWRITEBYTECODE=1 "$D/venv/bin/python" tests/demo_data.py
  [ $mode = dark ] && export ANRUF_DARK=1
  "$D/venv/bin/python" tests/fake_openai.py $s > $s/fake.txt & F=$!; until [ -s $s/fake.txt ]; do sleep .1; done
  ANRUF_FAKE_OPENAI=$(cat $s/fake.txt) ANRUF_HOME=$s ANRUF_SNAPSHOT=$out dist/Anruf.app/Contents/MacOS/Anruf 2>/dev/null & P=$!; PIDS+=($P)
  ( sleep 40; kill $P $F 2>/dev/null ) >/dev/null 2>&1 &
done
wait "${PIDS[@]}"; ls "$out"
