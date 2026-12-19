# Feature map

| Feature | Specs | Log marker |
|---|---|---|
| [strikePlanner](strikePlanner.md) | `spec/modules/strikePlanner` | `[ground] fireSupportPlan`, `[air] airTaskingOrder`, `[recon]` (check: `recon-check.sh`) |
| [missileSystem](missileSystem.md) | `spec/modules/missileSystem` | `[missileSystem]` |
| [landingOps](landingOps.md) | `spec/modules/landingOps` | `[amphibiousAssault]` `scope=phase` and `scope=landingOpsProcess` (check: `landing-check.sh`) |
| [ew](ew.md) | `spec/modules/ew` | `[gnssJamming]`, `[commsJamming]` (checks: `gnss-check.sh`; `comms-check.sh`, needs verbose=true); `[sigint]` (check: `sigint-check.sh`, needs verbose=true) |
| [runwayRepairment](runwayRepairment.md) | `spec/modules/runwayRepairment_spec.lua` | none (no logging) |
| [integratedAirDefenseSystem](integratedAirDefenseSystem.md) | `spec/modules/integratedAirDefenseSystem_spec.lua` | `[integratedAirDefenseSystem]` (verbose=false) |
| [unitStatusUI](unitStatusUI.md) | `spec/modules/unitStatusUI_spec.lua` | none |

Status per feature: `docs/features.md`. Module design: `docs/<module>/` or `docs/<module>.md`.

No spec and no caller found: `bearingOnlyLaunch`. `unitGenerator` is called from `unitStatusUI` (no dedicated spec). `assignMission` and `attackManager` are helpers called from strikePlanner/landingOps, covered by those features.
