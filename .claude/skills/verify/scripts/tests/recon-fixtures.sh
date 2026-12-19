#!/bin/bash
# Replay recon-check.sh over its fixtures:
#   pass*.log -> exit 0, fail-*.log -> exit 1,
#   full-pass*.log -> exit 0 (--full), full-fail-*.log -> exit 1 (--full),
#   old-build*.log -> exit 2.
# Usage: recon-fixtures.sh   Exit: 0 every fixture as expected, 1 otherwise.
scripts_dir=$(cd "$(dirname "$0")/.." && pwd)
bad=0
for f in "$scripts_dir"/fixtures/recon/pass*.log "$scripts_dir"/fixtures/recon/fail-*.log "$scripts_dir"/fixtures/recon/old-build*.log; do
  [ -e "$f" ] || continue
  name=$(basename "$f")
  want=1
  [[ $name == pass* ]] && want=0
  [[ $name == old-build* ]] && want=2
  bash "$scripts_dir/checks/recon-check.sh" "$f" >/dev/null 2>&1; got=$?
  if [ $got -eq $want ]; then echo "ok   $name"; else echo "BAD  $name exit=$got want=$want"; bad=1; fi
done
for f in "$scripts_dir"/fixtures/recon/full-pass*.log "$scripts_dir"/fixtures/recon/full-fail-*.log; do
  [ -e "$f" ] || continue
  name=$(basename "$f")
  want=1; [[ $name == full-pass* ]] && want=0
  bash "$scripts_dir/checks/recon-check.sh" --full "$f" >/dev/null 2>&1; got=$?
  if [ $got -eq $want ]; then echo "ok   $name (--full)"; else echo "BAD  $name (--full) exit=$got want=$want"; bad=1; fi
done
[ $bad -eq 0 ] && echo PASS || echo FAIL
exit $bad
