# integratedAirDefenseSystem

SAM and C2 disruption (IADS).

## Sub-features
See `docs/integratedAirDefenseSystem.md` if present, else `src/modules/integratedAirDefenseSystem*`.

## How to get to it (user POV)
Runs from destroy scripts `src/scripts/score/destroyUnits.lua` and `taiwaneseAssetIsDestroy.lua`. Not clicked.

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/integratedAirDefenseSystem_spec.lua`
- Tier 3: set `verbose=true` for its tag in `src/core/config.lua` first, then grep `[integratedAirDefenseSystem]`.

## Gotchas
- Specs stub `gameApi`; they prove logic only.
- Tag is verbose=false, so default logs show nothing.
