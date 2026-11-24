#!/bin/bash
# Replay landing-check.sh over its fixtures: pass*.log must exit 0, fail-*.log must exit 1.
# Usage: landing-fixtures.sh   Exit: 0 every fixture as expected, 1 otherwise.
dir=$(cd "$(dirname "$0")" && pwd)
bad=0
for f in "$dir"/fixtures/landing/pass*.log "$dir"/fixtures/landing/fail-*.log; do
  name=$(basename "$f")
  want=1; [[ $name == pass* ]] && want=0
  bash "$dir/landing-check.sh" "$f" >/dev/null 2>&1; got=$?
  if [ $got -eq $want ]; then echo "ok   $name"; else echo "BAD  $name exit=$got want=$want"; bad=1; fi
done
[ $bad -eq 0 ] && echo PASS || echo FAIL
exit $bad
