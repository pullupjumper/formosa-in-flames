# unitStatusUI

Side control panel: one React page (`htmls-app/src/pages/control-panel/`) with tabs OPORD, Game Mechanics, Deployment, Add Units, Schedule. Deployment covers missiles, GNSS jammers, C2/SAM doctrine, and the landing zone map (areas, plus lanes for China).

## Sub-features
`docs/frontend.md` (frontend conventions), `src/modules/unitStatusUI.lua` (`createControlPanel`).

## How to get to it (user POV)
CMO special action "Control panel": `src/scripts/{red,blue}/controlPanel.lua` call `createControlPanel`; registered in `src/core/init.lua`. The build inlines `src/htmls/control-panel.html` and fills its `window.__INJECT_*__` placeholders (`tools/build_lua_scenario.py`); the UI contract lives in `src/core/schema.lua`.

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/unitStatusUI_spec.lua`
- Landing zone map data: `verify.sh spec/modules/landingOps/mapOverlay_spec.lua` (not in `unitStatusUI_spec.lua`).
- Bundle check: `LC_ALL=C grep -cP '[^\x00-\x7F]' src/htmls/control-panel.html` must be 0. `window.__INJECT_*__` names still show up in `slim/main.lua`; that is the page JS reading the values (with defaults), not unfilled slots.
- Tier 3: user opens the panel in CMO. Frontend: `cd htmls-app && npm test`.

## Gotchas
- Specs stub `gameApi`; they prove logic only.
- HTML is injected into CMO's browser as CP950; the source must be ASCII only (see memory note on dialog encoding).
