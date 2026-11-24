# strikePlanner

Recon, targeting, ATO, and fire support plans for the PLA AI.

## Sub-features
See `docs/strikePlanner/` for the list.

## How to get to it (user POV)
The player starts the scenario in CMO. A Regular Time event in the scenario file (not in `src/`) runs `src/scripts/red/scheduledStrikePlanner.lua`, which calls `StrikePlanner.process`. `src/core/init.lua` only registers that script. Nothing to click.

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/strikePlanner`
- Tier 3: after the user plays a while, `bash .claude/skills/verify/scripts/latest-session.sh '\[ground\] fireSupportPlan|\[air\] airTaskingOrder'` should be greater than 0 (lines look like `... | total=N ok=N`), and no `Lua script execution error` in the session log.

## Gotchas
- `fireSupportPlan` stays silent until an FSEM is activated and not finished. A zero count early in a game is not a failure.
- Specs stub `gameApi`; they prove logic, not CMO behaviour.
- Tier 3 needs the user to run the game. Never claim it from specs alone.
