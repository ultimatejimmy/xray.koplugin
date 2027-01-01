#!/bin/sh
# Every test file in a process of its own, six at a time: a third of the time of spec_runner.lua alone.
# From the root of the repository: sh tools/run_all.sh
out=$(mktemp -d)
grep -o '"spec/[a-z0-9_]*_spec.lua"' tools/spec_runner.lua | tr -d '"' | sort -u |
    xargs -P 6 -I{} sh -c 'luajit tools/spec_runner.lua {} > "$0/$(basename {}).out" 2>&1' "$out"
bad=0
for f in "$out"/*.out; do
    grep -q '^Failed: 0' "$f" || { bad=1; echo "== $(basename "$f" .out)"; tail -15 "$f"; }
done
cat "$out"/*.out | awk '/^Passed:/{p+=$2} /^Failed:/{f+=$2} /^Skipped:/{s+=$2} END{print "Passed: " p; print "Failed: " f+0; print "Skipped: " s+0}'
rm -r "$out"
exit $bad
