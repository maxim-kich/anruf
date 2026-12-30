#!/bin/bash
# The real app hears a recorded sentence through a fake microphone (the real one is refused). Off screen, muted.
cd "$(dirname "$0")/.."; D="$HOME/Library/Application Support/Anruf"; s=$(mktemp -d)
for n in models venv; do ln -s "$D/$n" $s/$n; done
say -v Anna -o $s/mic.wav --data-format=LEI16@22050 "$1"
"$D/venv/bin/python" tests/fake_openai.py $s > $s/fake.txt & F=$!; until [ -s $s/fake.txt ]; do sleep .1; done
ANRUF_FAKE_OPENAI=$(cat $s/fake.txt) ANRUF_HOME=$s ANRUF_QUIET=1 ANRUF_FAKE_MIC=$s/mic.wav dist/Anruf.app/Contents/MacOS/Anruf >$s/out.txt 2>&1 & P=$!
sleep 3; sqlite3 $s/anruf.db "INSERT INTO calls(kind,due,topic,repeat,status) VALUES('appointment',strftime('%s','now'),'Arbeit','none','scheduled')"
for i in $(seq 40); do sleep 1; [ -n "$(sqlite3 $s/anruf.db "SELECT 1 FROM calls WHERE review IS NOT NULL")" ] && break; done
echo "said:  $1"; sqlite3 $s/anruf.db "SELECT 'heard: '||text||char(10)||corrections FROM turns WHERE role='you'"; echo "review after ${i}s: $(sqlite3 $s/anruf.db "SELECT COUNT(*) FROM calls WHERE review IS NOT NULL")"
grep -E '^(live|FAIL)' $s/out.txt || echo "NO LIVE TEXT"; cat $s/anruf.log; kill $P $F; echo "test data: $s"
