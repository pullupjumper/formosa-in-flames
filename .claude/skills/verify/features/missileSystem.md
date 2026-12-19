# missileSystem

Missile battery (TEL) life cycle: STATIC, REPOSITIONING, HIDE, RELOAD.

## Sub-features
See `docs/missileSystem/README.md` for the list.

## How to get to it (user POV)
The player starts the scenario in CMO. Several triggers: `src/scripts/scheduledReloadHideCheck.lua` (timer, `processSide`), `src/scripts/moveToPosition.lua` (unit arrives at a zone, `processArrival`), destroy scripts under `src/scripts/score/` (`processSupplyAssetDestruction`), and the control panel deploy buttons in `src/modules/unitStatusUI.lua`.

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/missileSystem`
- Tier 3: after the user plays a while, `bash .claude/skills/verify/scripts/latest-session.sh '\[missileSystem\] .*(Reload cycle|Position event|Initialize missile system)'` should be greater than 0, and no `Lua script execution error` in the session log.
- Tier 3 per unit: `bash .claude/skills/verify/scripts/checks/missile-timeline.sh [side]` (default China) lists each unit's actions of the latest run in order. A launcher should run `firing_ready` → `stow_countdown_started` → `move_launcher_to_reload_point` → `reload_started` → `missile_reload_finished` → `move_to_hide_area` → `concealed`; an emptied transloader `move_to_ammunition_transfer_point` → `transload_started` → `ammo_transload_finished` → `move_transloader_to_reload_point`. A unit that repeats `move_transloader_to_reload_point` without `reload_started` is stuck. Pass-through logs nothing.
- Tier 3 auto check: `bash .claude/skills/verify/scripts/checks/missile-check.sh [side] [loop]` (default China, loop 4). Exit 1 (`FAIL`) on a Lua script execution error, a `[FAIL]` or `[ERROR]` row (LogFormat sends them to a separate `[ERROR] side=<side>: <missile action>` block, which the check reads; GNSS and SIGINT blocks with the same prefix are skipped), a unit repeating one `move_*` / `unload_from_hide_area` action `loop` times, or a step not allowed by `scripts/checks/missile-flows.txt` (`FAIL flow: <unit>: <prev> -> <next> (#n)`). That file is the source of truth for the correct launcher and transloader flows; when the module's flow changes on purpose, update it in the same change. `OPEN` rows (reload or transload still running at log end) and `WARN` rows do not fail; `missile_reload_cancelled reason=no_resupply` and `ammo_transload_cancelled reason=no_canister_stock` are the expected exits after a transloader or canister stock is destroyed or runs out. Quote its `RESULT:` line and the stat sections.

## Gotchas
- Specs stub `gameApi`; they prove logic, not CMO behaviour.
- Tier 3 needs the user to run the game. Never claim it from specs alone.
