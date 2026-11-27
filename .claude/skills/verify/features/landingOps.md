# landingOps

Amphibious assault, logistics, and ship movement.

## Sub-features
See `docs/landingOps/` for the list.

## How to get to it (user POV)
The player starts the scenario in CMO. `src/scripts/red/amphibiousOps/landingCheck.lua` runs `LandingOps.process` every 5 minutes. ACV waves, admin offloading and fire support (`FireSupport.directFirePrep`, `FireSupport.scheduleAirRecon`, `FireSupport.evaluateGate`) all run inside that tick; there are no unit-enters-area events. Registered in `src/core/init.lua`. Nothing to click.

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/landingOps`
- Tier 3: after the user plays until the zones leave MOVING, run `bash .claude/skills/verify/scripts/landing-check.sh`. It reads the latest run and prints a rendered report that ends in `RESULT: PASS` or `RESULT: FAIL`. Exit 0 PASS, 1 FAIL, 2 no run marker or an old build (no `scope=phase` lines, no `time=` on the heartbeat), 3 no landingOps data yet. The rules are in the script header.
- Log markers: `[amphibiousAssault] ... scope=phase zone= from= to= time=` is one phase hop, `[amphibiousAssault] ... scope=landingOpsProcess elapsedSec= time=` is the per-tick heartbeat. Other tags: `[amphibiousLogistics]`, `[adminOffloading]`.
- `landing-check.sh <file>` checks a saved log instead (no session-log check). Fixtures: `.claude/skills/verify/scripts/fixtures/landing/` (`pass*.log`, `fail-*.log`, `full-*.log`). After editing the check, run `bash .claude/skills/verify/scripts/landing-fixtures.sh`; it must print `PASS`. It replays only `pass*` and `fail-*`: the `full-*` fixtures check `obstacle.clearSec` from the live `config.lua`, so replay them by hand with `landing-check.sh --full <file>` and expect `full-pass` to fail when `clearSec` is above 5 minutes. Most fixtures still use the pre-split `Clear obstacles` / `Start obstacle clearing` lines; current builds write `Breach lanes` instead.
- Breachers and the land minefield: the same check replays `Mark breachers`, `Launch breachers`, `Breach lanes` (`event=obstacle_cleared|mines_cleared|sealed`), `Cross land minefield` and `March to airfield` (ACVs from the rally row to the airfield; a row on a lane that is not open fails, `no_airfield_reference_points` warns). The `zones` table has one row per zone with the columns `seats breachers opened sealed crossed marched`. A lane opens only after a breacher waits `landMine.clearSec` at the minefield front, so play at least that long past ASSAULT_LANDING before expecting `opened>0`. The zone needs real `LAND_MINEFIELD_*` reference points in the scen; without them `Start mine clearing` fails with `lane_reference_points_not_set` and the zone never leaves WAITING_ASSAULT.
- Full run: set `config.red.amphibOps.debug.enabled = false`, rebuild, play until every zone is done, then `landing-check.sh --full`. It also fails a zone that never reached COMPLETED, a zone with no `Admin offloading` report, and an OBSTACLE_CLEARING stay shorter than `obstacle.clearSec`. A debug build fails `--full` on purpose.

## Gotchas
- `config.red.amphibOps.debug.enabled` (fast-forward to `startPhase`, `teleportLanding`) is committed as `true`. Check it before a Tier 3 build, and say which mode the user played.
- Specs stub `gameApi`; they prove logic, not CMO behaviour.
- Tier 3 needs the user to run the game. Never claim it from specs alone.
