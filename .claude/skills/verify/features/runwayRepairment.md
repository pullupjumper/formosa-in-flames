# runwayRepairment

Repairs damaged runways.

## Sub-features
`docs/features.md` (runwayRepairment section) and `src/modules/runwayRepairment.lua`.

## How to get to it (user POV)
Timer script `src/scripts/scheduledRunwayRepairment.lua` (`repairSide`) and event script `runwayIsDamaged.lua` (`processRunwayDamage`).

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/runwayRepairment_spec.lua`
- Tier 3: no log tag, so only the session log check: no `Lua script execution error`. Ask the user to watch a damaged runway get repaired.

## Gotchas
- Specs stub `gameApi`; they prove logic only.
- Nothing to grep in LuaHistory.
