# strikePlanner

Recon, targeting, ATO, and fire support plans for the PLA AI.

## Sub-features
See `docs/strikePlanner/` for the list.

## How to get to it (user POV)
The player starts the scenario in CMO. A Regular Time event in the scenario file (not in `src/`) runs `src/scripts/red/scheduledStrikePlanner.lua`, which calls `StrikePlanner.process`. `src/core/init.lua` only registers that script. Recon also runs from `src/scripts/red/aircraftAirborne.lua` (takeoff event, `StrikePlanner.skipReconTransit`). Nothing to click.

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/strikePlanner`
- Tier 3: after the user plays a while, `bash .claude/skills/verify/scripts/latest-session.sh '\[ground\] fireSupportPlan|\[air\] airTaskingOrder'` should be greater than 0 (lines look like `... | total=N ok=N`; `ok=` appears only when there are OK rows). Add `|\[recon\] reconQueue` to see the recon queue., and no `Lua script execution error` in the session log.

## Gotchas
- `fireSupportPlan` stays silent until an FSEM is activated and not finished. A zero count early in a game is not a failure.
- `config.red.recon.debug` (`skipTransit`, `skipEndTime`) is committed with `enabled = true`: UAVs jump to waypoint 2 on takeoff and recon settles without waiting for `endTime`. Check it before a Tier 3 build. `skipTransit` logs nothing; only `[recon] reconQueue` rows show its effect.
- Specs stub `gameApi`; they prove logic, not CMO behaviour.
- Tier 3 needs the user to run the game. Never claim it from specs alone.
