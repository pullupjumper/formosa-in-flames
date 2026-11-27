# integratedAirDefenseSystem

SAM and C2 disruption (IADS).

## Sub-features
See `docs/integratedAirDefenseSystem.md` if present, else `src/modules/integratedAirDefenseSystem*`.

## How to get to it (user POV)
Runs from destroy scripts `src/scripts/score/destroyUnits.lua` and `taiwaneseAssetIsDestroy.lua`. The control panel (`src/modules/unitStatusUI.lua`) also calls it: "Add C2 facilities" (`deployC2Facilities`), relinking rebuilt units (`relinkRebuiltUnits`), and SAM doctrine and reassignment (`setSamDoctrine`, `reassignSamUnits`). Node state is built at init only when `saveData.<side>.iads.enabled` is set.

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/integratedAirDefenseSystem_spec.lua`
- Tier 3: set `verbose=true` for its tag in `src/core/config.lua` first, then grep `[integratedAirDefenseSystem]`.

## Gotchas
- Specs stub `gameApi`; they prove logic only.
- Tag is verbose=false, so default logs show only `Logger.error` lines, such as `[ERROR] Failed to create C2 facilities` (no module tag). Grep `\[ERROR\]` too.
- `docs/integratedAirDefenseSystem.md` is stale: it names `removeDestroyedUnitContextFromIADS` (now `removeDestroyedUnitFromC2`) and an `addC2Facilities.lua` script (now a control-panel action).
