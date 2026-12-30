#!/bin/bash
# A first start on an empty Mac: the app downloads everything (about 190 MB) into a throwaway folder and starts. Nothing is shown.
cd "$(dirname "$0")/.."; s=$(mktemp -d); t=$(date +%s)
ANRUF_SETUP=1 ANRUF_HOME=$s/a dist/Anruf.app/Contents/MacOS/Anruf 2>&1 | awk '/setup [0-9]/{n++; if(n%5) next} {print; fflush()}'
echo "took $(($(date +%s) - t)) s, $(du -sm $s/a | cut -f1) MB on disk"; ls -l $s/a/models | awk 'NR>1{print $5,$9}'; ls $s/a; echo "test data: $s"
