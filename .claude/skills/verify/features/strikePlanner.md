# strikePlanner

Recon, targeting, ATO, and fire support plans for the PLA AI.

## Sub-features
See `docs/strikePlanner/` for the list.

## How to get to it (user POV)
The player starts the scenario in CMO. A Regular Time event in the scenario file (not in `src/`) runs `src/scripts/red/scheduledStrikePlanner.lua`, which calls `StrikePlanner.process`. Recon also runs from `src/scripts/red/aircraftAirborne.lua` (takeoff event, `StrikePlanner.skipReconTransit`) and `src/scripts/red/launchWZ8.lua` (H-6N enters release area, `StrikePlanner.launchWZ8`). `src/core/init.lua` registers those scripts. Nothing to click.

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/strikePlanner`
- Tier 3 (ATO / FSP): after the user plays a while, `bash .claude/skills/verify/scripts/latest-session.sh '\[ground\] fireSupportPlan|\[air\] airTaskingOrder'` should be greater than 0 (lines look like `... | total=N ok=N`; `ok=` appears only when there are OK rows), and no `Lua script execution error` in the session log.
- Tier 3 (recon & tracking): run `bash .claude/skills/verify/scripts/checks/recon-check.sh`. It reads the latest run and prints a rendered report ending in `RESULT: PASS` or `RESULT: FAIL`. Exit 0 PASS, 1 FAIL, 2 no run marker or an old build (no `time=` on `reconQueue`), 3 no `[recon]` data yet. The full rule list is in the script header.
- Log markers:
  - `[recon] reconQueue: Process queue time="..." | total=...` (UAV rows carry `guid=`; `action=launch` also carries `endTime=` and `template=`; `FAIL` rows route to `[ERROR] reconQueue: Process queue time="..."`).
  - `[recon] [OK] ... action=launch_wz8 guid=... carrierGuid=... scope=launchWZ8` (H-6N to WZ-8 handoff; failures log `[ERROR] [FAIL] module=recon ... scope=launchWZ8`).
  - `[recon] [OK] ... action=assign_tracking guid=... target=... scope=targetTracking` and `[SKIP] ... reason=no_available_uav scope=targetTracking` (untracked UAV errors log `[ERROR] [FAIL] module=recon ... scope=targetTracking`).
  - `[recon] [RESUME] ... scope=frontlineRedirect` (sticky one-shot).
- `recon-check.sh <file>` checks a saved log instead (skips the session-log check). Fixtures live in `.claude/skills/verify/scripts/fixtures/recon/` (`pass*.log`, `fail-*.log`, `full-pass*.log`, `full-fail-*.log`). After editing the check, run `bash .claude/skills/verify/scripts/tests/recon-fixtures.sh`; it must print `PASS`.
- Full run: set `config.red.recon.debug.enabled = false`, rebuild, play, then run `bash .claude/skills/verify/scripts/checks/recon-check.sh --full`. It also fails if `debug.enabled = true` in `src/core/config.lua` or if any UAV completes or updates tracking before its `endTime`.

## Gotchas
- `fireSupportPlan` stays silent until an FSEM is activated and not finished. A zero count early in a game is not a failure.
- `config.red.recon.debug` (`skipTransit`, `skipEndTime`) is committed with `enabled = true`: UAVs jump to waypoint 2 on takeoff and recon settles without waiting for `endTime`. Check it before a Tier 3 build. `skipTransit` logs nothing; only `[recon] reconQueue` rows show its effect. A debug build fails `recon-check.sh --full` on purpose.
- Combat attrition (`destroyed_before_end_time`) and lost tracking contacts (`tracking_target_lost` with `missionStatus=completed`) log as `WARN` in `recon-check.sh`, not `FAIL`, while `speed_not_configured`, `launch_failed`, `abort_launch`, and `uav_not_in_recon_queue` fail the check.
- Specs stub `gameApi`; they prove logic, not CMO behaviour.
- Tier 3 needs the user to run the game. Never claim it from specs alone.
