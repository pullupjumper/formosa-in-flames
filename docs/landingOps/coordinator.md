# coordinator — 兩棲作戰流程協調

> 原始碼：`src/modules/landingOps/coordinator.lua`

**職責**：驅動各作戰區（zone）的階段機推進、貨物補運、火力支援暫停閘門

---

## 概述

coordinator 是 Landing Operations 的主流程引擎。[門面](README.md#門面-api)的 `process` 每 5 分鐘呼叫一次 `Coordinator.process`，傳入 `config`、`SBJ__LandingOpsState` 與 `{ contacts, currentTime, filteredShips }`。coordinator 只做編排與判斷，實際動作委派給各階段模組。

三條主線：

1. **逐區階段推進**：對每個 zone 依當前 `phase` 執行對應的 step 函式
2. **貨物補運**：已啟動空/機降任務的 zone，定期重新裝載
3. **火力支援暫停閘門**：依 SRBM 庫存與各 zone 到位狀況，暫停／恢復偵察驅動的 SRBM 打擊

```mermaid
flowchart TD
    PROC["process"]
    ZONE["processZone（每個 zone）"]
    CARGO["processRemainingCargoTransfer"]
    GATE["FireSupportGate.evaluate"]

    PROC --> ZONE --> CARGO --> GATE
```

---

## 階段機

每個階段是一個 `SBJ__PhaseStep` 函式，登記在 `PHASE_STEPS` 表。`processZone` 依表的順序走一遍，phase 吻合的 step 才執行。

```mermaid
flowchart TD
    A["MOVING"] --> B["WAITING_ARRIVAL"]
    B --> C["WAITING_ASSAULT"]
    C --> D["MINE_CLEARING"]
    D --> E["BOAT_ASSAULT"]
    E --> F["OBSTACLE_CLEARING"]
    F --> G["ASSAULT_LANDING"]
    G --> H["WAITING_ADMIN_OFFLOADING"]
    H --> I["COMPLETED"]
```

| 階段 | 離開條件 | 離開時的動作 |
|---|---|---|
| `MOVING` | 到達 `triggers.amphibiousOps.startTime` | `ShipMovement.moveToHoldingAreas` 發出全部命令 |
| `WAITING_ARRIVAL` | `ShipMovement.findArrivedFleet`：還活著的艦都在待命點 `holding.arrivalNm` 內，或第一艘到達後過了 `holding.timeoutSec` | 轉移貨物；Taoyuan 另有特例 |
| `WAITING_ASSAULT` | 接觸數 < `contactThreshold`，或等待達 `periodSec` | `MineClearing.startMineClearing` + 記錄機降開始時間 |
| `MINE_CLEARING` | `updateMineClearing` 回報 082 全部完成 | `AssaultBoat.pairBoats` + `AcvWave.assignBreacherSeats` + `ObstacleClearing.buildCells` + `ShipMovement.moveToLaunchStations` + `HeliWave.schedule`（估第一波放飛時間） |
| `BOAT_ASSAULT` | 第一艘衝鋒舟登岸（`findLandedLaneIdSet` 非空） | — |
| `OBSTACLE_CLEARING` | 第一條灘際通道破好（`ObstacleClearing.hasClearedLane`） | — |
| `ASSAULT_LANDING` | `air.attackHelicopter.zone` 內 ZBD-05 + ZTD-05 ≥ `landing.beachheadVehicles`，或泛水出發線內已沒有船載著 ACV（船被擊沉或車被打掉時不會卡住） | — |
| `WAITING_ADMIN_OFFLOADING` | 泛水出發線清空：沒有沒放的兩棲車、氣墊船、衝鋒舟 | 每 tick `AdminOffloading.update`；它回報停擺（任一組船或浮橋損失）才轉 `COMPLETED` |

`HeliWave.update` 每區每 tick 執行（計畫建立後），不隨階段結束而停，見 [heliWave](heliWave.md)。

`DirectFirePrep.attackAirlandingZone` 每區每 tick 執行，在 `BOAT_ASSAULT` 到 `ASSAULT_LANDING` 讓到位的 052D 壓制空/機降區，見 [directFirePrep](directFirePrep.md)。

從 `BOAT_ASSAULT` 起，每 tick 在階段 step 之後跑灘際通道：`launchBoats`、`updateBoats`、`ObstacleClearing.update`（每條通道各自破障、排雷）、`InlandAdvance.update`。換階段只看條件，不等每艘舟。`ASSAULT_LANDING`、`WAITING_ADMIN_OFFLOADING`、`COMPLETED`（`Phase.isAtOrAfter(phase, ASSAULT_LANDING)`）每 tick 另跑氣墊船，見 [hovercraft](hovercraft.md)。

### 為什麼一個 tick 能跨好幾個階段？

step 之間**不互斥**：前一個 step 推進 phase 後，表中下一個 step 在同一 tick 立刻吻合並執行。這是刻意的，除錯快轉時（見 [debugFlow](debugFlow.md)）一個區可以在單一 tick 內從 `MOVING` 衝到 `BOAT_ASSAULT`。順序依賴表的排列，新增階段時要照作戰順序插入。

每次 step 之後 phase 若變了，`processZones` 記一行 `[OK] scope=phase zone=… from=… to=… time=…`（tag `AMPHIBIOUS_ASSAULT`，`time` 為 tick 的模擬時間）。跨幾個階段就記幾行，這是階段轉換唯一的 log 出口，`landing-check.sh` 靠它檢查階段順序。

### 為什麼氣墊船的放出要等第一波車？

氣墊船載的是重裝備，不能搶在兩棲車之前佔住通道。`stepHovercraft` 只在 `AcvWave.isFirstWaveFull` 成立後才呼叫 `launchHovercraft`；但 `updateHovercraft` 每 tick 都跑，因為已出發的船要持續追蹤到達。

### 灘頭條件為什麼暫用 ZBD-05？

`stepAssaultLanding` 用 `ZoneCount.countLandedUnits` 查 `air.attackHelicopter.zone` 內有沒有 ZBD-05。這是占位邏輯，程式碼內標了 TODO；真正的條件（站穩灘頭、絕對安全）還沒設計，所以 `WAITING_ADMIN_OFFLOADING` 目前也不檢查任何條件。

---

## 各區空中設定

`startZoneAirSetup` 在每個 zone 離開 `WAITING_ARRIVAL` 時依該區 `zone.air` 設定觸發：

1. `zone.air.transportAircraft` 有值時，`AmphibiousLogistics.transferTransportAircraftCargo` 對陸基運輸機隊轉貨
2. [directFirePrep](directFirePrep.md) 的 `scheduleAirRecon`：`zone.air.reconTemplate` 有值時，經 [strikePlanner 門面](../strikePlanner/README.md) 的 `StrikePlanner.addReconEntry` 排入一架 GJ-11 偵察（轉發至 [`Recon.addEntry`](../strikePlanner/recon.md)）

`addEntry` 未傳 `startTime` 時以當前遊戲時間為起飛錨點。插入是**有條件**的：偵察佇列沒有可錨定的衛星空窗，或同 `templateId` 的 UAV 已覆蓋該空窗時就不插入，兩棲流程不受影響。

---

## 貨物補運

`lastCargoLoadAt` 由 coordinator 在離開 `WAITING_ASSAULT` 時寫入（本 tick 的 `currentTime`）。`processRemainingCargoTransfer` 對它已設定的 zone，距上次裝載達 `heliWave.cargoReloadSec` 就呼叫 `AmphibiousLogistics.transferRemainingCargos`，成功才重設計時器。失敗時下個 tick 會再試。

---

## 火力支援暫停閘門

`process` 末尾呼叫 [fireSupportGate](fireSupportGate.md) 的 `evaluate`，防止 SRBM 在艦隊抵達之前耗盡彈藥。coordinator 只負責傳入 `MissileSystem.getAmmoInventory`，並在閘門切換時寫 log。

---

## 公開 API

| 函式 | 說明 |
|---|---|
| `process(config, landingState, params)` | 唯一入口。`params` 為 `SBJ__LandingTickParams`（`contacts`、`currentTime`、`filteredShips`） |

---

## 設定

| 路徑 | 用途 |
|---|---|
| `config.red.amphibOps.periodSec` | `WAITING_ASSAULT` 的等待上限（秒） |
| `config.red.amphibOps.heliWave.cargoReloadSec` | 補運貨物的間隔 |
| `config.red.amphibOps.formation.holding.arrivalNm` | 艦離待命點多近算到達 |
| `config.red.amphibOps.formation.holding.timeoutSec` | 第一艘到達後最多再等多久 |
| `config.red.amphibOps.zones[].air.contactThreshold` | 空/機降區可接受的最大接觸數 |

---

## 相關模組

- 各階段模組見 [README](README.md#模組一覽)
- [fireSupportGate](fireSupportGate.md) — 火力支援暫停閘門
- [missileSystem/init](../missileSystem/init.md) — `getAmmoInventory` 提供閘門所需的庫存報告
- [strikePlanner/recon](../strikePlanner/recon.md) — 反向讀取 `fireSupportOnHold`
