# unitStatusUI

Side control panel with deploy buttons (missile, GNSS jamming).

## Sub-features
See `docs/frontend.md` if present, else `src/modules/unitStatusUI*`.

## How to get to it (user POV)
CMO special action "Control panel" (`createControlPanel`), registered in `src/core/init.lua`.

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/unitStatusUI_spec.lua`
- Tier 3: user opens the panel in CMO. Frontend: `cd htmls-app && npm test`.

## Gotchas
- Specs stub `gameApi`; they prove logic only.
- HTML is injected into CMO's browser as CP950; the source must be ASCII only (see memory note on dialog encoding).
