#!/bin/bash
# Read-only: is this checkout worth verifying? Exit 1 if a hard requirement is missing.
cd "$(git rev-parse --show-toplevel)" || exit 1
bad=0
chk() { if eval "$2" >/dev/null 2>&1; then echo "ok    $1"; else echo "FAIL  $1"; bad=1; fi; }
chk "busted on PATH"        "command -v busted"
chk "luajit on PATH"        "command -v luajit"
chk "lua5.4 + luac5.4 (CMO runs Lua 5.4)" "command -v lua5.4 && command -v luac5.4"
chk "python3 build tool"    "command -v python3"
if [ -n "$CMO_DIR" ] && [ -d "$CMO_DIR/Logs" ]; then echo "ok    CMO_DIR=$CMO_DIR"; else echo "warn  CMO_DIR unset or no Logs/ (log checks unavailable; ask the user)"; fi
echo "branch: $(git branch --show-current)  dirty files: $(git status --short | wc -l)"
exit $bad
