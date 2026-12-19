---
name: verify
description: Prove a change works in Formosa in Flames, a Command - Modern Operations (CMO) Lua scenario. Runs the busted behaviour specs, builds the single-file bundle, load-tests it under Lua 5.4, and reads CMO runtime logs. Use after editing src/, before saying done, or when asked to run or verify the scenario.
---

# Verify (Formosa in Flames)

There is no server or UI to start. The real app is `Command.exe`, a Windows GUI game. It cannot be launched or driven from WSL, so proof has three tiers. Say which tier you reached. Never claim Tier 3 without log lines.

| Tier | What it proves | Who runs it |
|---|---|---|
| 1. busted specs | module behaviour with CMO API stubbed | agent |
| 2. bundle smoke | `slim/main.lua` builds, parses, loads under Lua 5.4 (CMO's runtime) | agent |
| 3. real CMO | the scenario runs in the game | user plays, agent reads logs |

## Doctor
`bash .claude/skills/verify/scripts/doctor.sh` checks tools and `CMO_DIR`. Run it first when anything looks off. Exit 1 means a hard tool is missing.

## Launch (Tier 1 + 2)
`bash .claude/skills/verify/scripts/verify.sh [spec/path]` (about 45s; `SKIP_FRONTEND=1` skips the frontend steps)
- Runs, in order: busted, `bin/build.sh -c -n -l -i` (LuaLS lint, layout check, plus bundle; never touches the `.scen`), `scripts/lib/smoke.lua`, then `htmls-app` vitest and eslint.
- Pass = prints `PASS`: busted `0 failures / 0 errors`, `SMOKE_OK`, vitest all passed, eslint no output.
- LuaLS and layout checks (`tools/check_layout.py`) only warn and never fail the script. Read the `LuaLS` and `Lua layout` lines in `summary.txt`: both must say `no problems`. If either lists issues, run `bash bin/build.sh -c -n -l -i -v` and make sure none came from your change.
- `[ERROR] saveData is nil` in smoke output is expected (no CMO state).
- After editing `src/core/schema.lua` UI contract, the full build (`bin/build.sh` without `-n`) regenerates types; run it once and re-verify.

## Drive
Tier 1: a failing-then-passing spec for the changed behaviour. Specs assert through `src.utils.gameApi` stubs (see `spec/support/autoRevert.lua`). Test what a caller can observe, not internals.
Tier 2 catches what specs miss: bundle order, load-time nil globals, Lua 5.4 syntax.
Tier 3: build into a COPY of the scen, never the user's only copy:
`cp "<scen>" /tmp/verify.scen && bash bin/build.sh -s /tmp/verify.scen`, then ask the user to load it in CMO and play. If they want the real scen, they decide. Add `-p` only for a play build (`isEditMode=false`).
Then read logs with the helper (never hardcode `CMO_DIR`). `LuaHistory_<date>.txt` is one file per day and every run appends to it, so never grep the whole file. `src/core/init.lua` writes `[LOG] [init] YYYY-MM-DD HH:MM:SS` at the start of each run; the helper cuts at the last one:
- `bash .claude/skills/verify/scripts/latest-session.sh --errors` must say `no Lua script execution error` (newest session log).
- `bash .claude/skills/verify/scripts/latest-session.sh '<ERE>'` prints matching lines of the latest run only; the match count and run start time go to stderr. Quote the start time in your report so the user can check it is their run.
- No arg prints the whole latest run. Exit 2 = no marker found: the scen was built before that line existed, so rebuild, inject, and play again.
- missileSystem: `bash .claude/skills/verify/scripts/checks/missile-check.sh [side]` must print `PASS` (details in `features/missileSystem.md`).
- commsJamming: `bash .claude/skills/verify/scripts/checks/comms-check.sh` must print `PASS` (details in `features/ew.md`).
- gnssJamming: `bash .claude/skills/verify/scripts/checks/gnss-check.sh` must print `PASS` (details in `features/ew.md`).
- sigint: `bash .claude/skills/verify/scripts/checks/sigint-check.sh` must print `PASS` (needs `[sigint]` verbose=true; details in `features/ew.md`).
- landingOps: `bash .claude/skills/verify/scripts/checks/landing-check.sh` must print `PASS` (details in `features/landingOps.md`).
- recon & tracking: `bash .claude/skills/verify/scripts/checks/recon-check.sh` must print `PASS` (details in `features/strikePlanner.md`).
- Before a Tier 3 build, check the committed debug shortcuts `config.red.amphibOps.debug` and `config.red.recon.debug`, and tell the user which mode they are playing.
- Every `*-check.sh` prints one shared layout (title, FAIL/WARN/OPEN lists, stat sections, last line `RESULT: PASS` or `RESULT: FAIL (x fail, y warn)`). Quote the `RESULT:` line. `RAW=1` prints the plain line protocol instead.
- See `features/` for the marker per feature.
- `CachedChunk:N` in an error means line N of `slim/main.lua`.

## Evidence
Written to `.claude/verify-evidence/<stamp>/` (`busted.txt`, `build.txt`, `smoke.txt`, `summary.txt`). Quote the busted summary line and `SMOKE_OK` in your report. For Tier 3, quote the log lines and their timestamps. Specs prove stubbed behaviour only, so say so.

## Cleanup
`slim/` is gitignored build output; leave it or delete it. `rm -f /tmp/verify.scen` if you made it. Do NOT delete `.claude/verify-evidence/`. Do not edit `slim/` by hand.

## Isolation
One CMO install, one game at a time. Never write into a scen the user has open. Logs are shared, so match by timestamp.

## Feature map
`features/README.md`.
