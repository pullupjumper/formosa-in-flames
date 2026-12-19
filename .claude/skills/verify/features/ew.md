# ew

GNSS/comms jamming and SIGINT.

## Sub-features
See `docs/ew/` for the list.

## How to get to it (user POV)
The player starts the scenario in CMO. commsJamming (`src/scripts/red/commsJamming.lua`) and sigint (`collectSigint.lua`) run on timers. GNSS jamming has no timer: jammers are deployed from the control panel (`unitStatusUI.lua`), and each jammer zone has a repeatable Unit Enters Area event that runs `GnssJamming.processJamming` on enemy weapons. Jammer-destroyed events in `src/scripts/score/` only remove the zone and its event (`result=removed`).

## Driving it with busted + CMO logs
- Tier 1: `bash .claude/skills/verify/scripts/verify.sh spec/modules/ew`
- Tier 3 gnssJamming: deploy jammers (Add units menu `addGnssJammers`, or the control panel), let enemy weapons fly into a zone, then `bash .claude/skills/verify/scripts/checks/gnss-check.sh` must print `PASS`. It replays every `[gnssJamming]` line of the latest run: each deploy's `created=` matches its OK rows, no jammer is added twice, every removed jammer is re-added, no add failed, and each jam line has a known result with the right tag (jammed is OK, resisted and not_guided are SKIP). `no_weapon`/`no_course` errors FAIL. It prints the jam rate of guided weapons; compare it by eye with `jammingResistance` in `config.lua` (about 50% at resistance 50). The rules and exit codes are in the script header. Exit 2 means the scen predates `GnssJamming.replaceJammers`: rebuild and play again. Exit 3 means no `[gnssJamming]` line at all.
- Tier 3 sigint: `bash .claude/skills/verify/scripts/checks/sigint-check.sh` must print `PASS`. It replays every `[sigint]` report of the latest run: `units=`/`processed=`/`detections=` match the rows, a C2 node always emits (C2 is recognised by its name: `ROCC/`, `TAAOC/`, or `C2 Facility`), a launcher never claims the C2 reason, and the autodetectable state holds (a hit while autodetectable logs `auto_enabled`, a miss while autodetectable logs `decayed`). It reads `maxCount` from `config.lua`. Exit 3 means no `[LOG] [sigint]` line: set `[constants.TAGS.SIGINT] = { verbose = true }` in `config.logging`, rebuild, play. `unit_not_found` rows are WARN, not FAIL.
- Tier 3 commsJamming: `bash .claude/skills/verify/scripts/checks/comms-check.sh` must print `PASS`. It replays every `[commsJamming]` report of the latest run against the jamming rules (one jam per target per tick, a spell lasts `recoveryTime.min + 1` to `recoveryTime.max + 1` ticks, `limit` nearest targets per jammer) and reads `limit` and `recoveryTime` from `config.lua`. The rules and exit codes are in the script header. Exit 2 means the scen was built before rows carried `guid=` and the header `time=`: rebuild and play again. Exit 3 means no `[commsJamming]` report: either verbose is off (see Gotchas) or no jammer was airborne.

## Gotchas
- `[commsJamming]` and `[sigint]` are both `verbose=false` in `src/core/config.lua` (`config.logging.modules`). Set the one you check to `verbose = true`, rebuild, play. With comms off nothing prints (its rows are only OK or SKIP); with sigint off only the `[ERROR]` half (`unit_not_found`) is logged. `[gnssJamming]` is `verbose=true`.
- A commsJamming tick with no attempts and no RTB prints nothing, so count ticks by `time=`, never by report count.
- Specs stub `gameApi`; they prove logic, not CMO behaviour.
- Tier 3 needs the user to run the game. Never claim it from specs alone.
