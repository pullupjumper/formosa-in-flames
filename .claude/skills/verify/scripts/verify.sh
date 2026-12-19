#!/bin/bash
# Tiers 1+2 proof. Never touches the .scen. Evidence -> .claude/verify-evidence/<stamp>/
# Usage: verify.sh [busted-path]   focus the Lua specs (default: spec = all)
# Env:   SKIP_FRONTEND=1 skips htmls-app checks (use when you did not touch htmls-app/)
cd "$(git rev-parse --show-toplevel)" || exit 1
target="${1:-spec}"
out=".claude/verify-evidence/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out"
rc=0
step() { echo "== $1" | tee -a "$out/summary.txt"; }

step "busted ($target)"
busted --lua=luajit "$target" >"$out/busted.txt" 2>&1 || rc=1
tail -1 "$out/busted.txt" | tee -a "$out/summary.txt"

step "build bundle + LuaLS + layout (warn only, but do not add new warnings)"
bash bin/build.sh -c -n -l -i >"$out/build.txt" 2>&1 || { echo "BUILD_FAIL" | tee -a "$out/summary.txt"; rc=1; }
grep -E "LuaLS|Diagnosis complete|Lua layout" "$out/build.txt" | tee -a "$out/summary.txt"

step "bundle smoke (Lua 5.4)"
lua5.4 .claude/skills/verify/scripts/lib/smoke.lua slim/main.lua >"$out/smoke.txt" 2>&1 || rc=1
grep -E "SMOKE_OK|LOAD_FAIL|RUN_FAIL" "$out/smoke.txt" | tee -a "$out/summary.txt"

if [ -z "$SKIP_FRONTEND" ] && [ -d htmls-app/node_modules ]; then
  step "frontend vitest"
  (cd htmls-app && npm test --silent) >"$out/frontend-test.txt" 2>&1 || rc=1
  grep -E "Tests |Test Files " "$out/frontend-test.txt" | tee -a "$out/summary.txt"
  step "frontend eslint"
  (cd htmls-app && npm run lint --silent) >"$out/frontend-lint.txt" 2>&1 || { echo "ESLINT_FAIL (see frontend-lint.txt)" | tee -a "$out/summary.txt"; rc=1; }
else
  step "frontend skipped"
fi
echo "evidence: $out"; [ $rc -eq 0 ] && echo PASS || echo FAIL
exit $rc
