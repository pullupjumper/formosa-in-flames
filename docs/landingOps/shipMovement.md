# shipMovement — 登陸艦隊移動與佈陣

> 原始碼：`src/modules/landingOps/shipMovement.lua`

**職責**：預算各型登陸艦的等待位置，並驅動艦隊與 SAG 的兩段航程：集結區到等待區，再從展開線到就位帶

---

## 概述

shipMovement 管登陸艦隊的兩段航程。第一段在登陸作戰一開始：登陸艦從集結區（`fleet.stagingArea`）移動到等待區（`movement.holdingAreas`：登陸母艦乘載區 `mothership`、登陸艦艇展開線 `deployLine`），每型艦占一列，形成分層編隊。

位置分兩步算：

1. 開局由門面 `LandingOps.init` 呼叫 `buildHoldingPositions`，把每區每列的位置陣列寫入 `calculationResult`（型別 `SBJ__OperationZoneCalculationState`，見 `schema.lua`）
2. 每次 `moveToHoldingAreas` 把集結區內的艦依序派到所屬列的下一個位置，並推進該列的 `locationIndex`

SAG（水面行動群）護航編隊另外處理，以驅逐艦為中心、護衛艦在左右翼。

第二段在反水雷完成後：展開線上的 LST 前進到離岸 `launchStationNearNm`～`launchStationFarNm` 的就位帶（中心約在泛水出發線），SAG 移到兩棲載具集結區，見 [LST 就位](#lst-就位)。

---

## 艦型分層佈局

Type 075 的參考點（`fleet.groups[].to.startingPoint`）只決定各列離岸多遠：其餘列依 `SHIP_ROW_LAYOUT` 逐列往海岸方向推算。左右位置以 `landing.laneCenter` 那條登陸方向線為中心：全區共用一組對稱的直行（column），間距 `horizontalDistanceNm`，每列的艦放在中間的直行，由右往左。

直行數取最寬一列的艦數，至少 Type 082 數 + 1；若「直行數 − 1 − Type 082 數」為單數再加 1。水際通道排在直行之間的空隙（見 [laneGeometry](laneGeometry.md)），這樣通道會剛好以 `laneCenter` 為中心。

```
 登陸母艦乘載區（mothership）
   type075  → [075] [075] ...
   type071  → [071] [071] ...
   type076  → [076] [076] ...
        ↕ deployLineSetbackNm
 登陸艦艇展開線（deployLine）
   barge → roro → ferry → type072a → type072iii → type073a → type082
```

只有 `barge` 相對 `type075` 用 `deployLineSetbackNm`，其餘列相對前一列用 `verticalDistanceNm`。列的順序以程式碼的 `SHIP_ROW_LAYOUT` 為準。

### 為什麼要比對兩次（DBID、再名稱）？

Ferry、RORO、Barge 三者在 `SHIP_ROWS` 裡有的共用同一個 DBID（Ferry 與 RORO 都是 `PLATFORMS.FERRY`），只能靠單位名稱分辨。`findShipRowKey` 先找沒有 `name` 欄位的列（DBID 比對），沒中再找有 `name` 的列，所以名稱列不會搶走一般艦的 DBID。都沒中就不動它，例如拖船；不記一列，只把數量累計到報告標題的 `unmatched=N`。

---

## SAG 護航編隊

`moveSag` 讓 SAG 群組沿 `to.holdingArea` 航行。快轉模式（見 [debugFlow](debugFlow.md)）時改成直接瞬移並排好陣型，由 `teleportSagToFormation` 完成；第二段航程的 SAG 就位也共用它。

| 艦型 | 位置 |
|---|---|
| 052D 第一艘 | 等待區終點（編隊中心） |
| 052D 其餘 | 中心後方（`heading - 180`）1.5 nm |
| 054A 第一艘／第二艘 | 左翼／右翼，偏離 45°、距中心 1.5 nm |

---

## LST 就位

`moveToLaunchStations` 由 [coordinator](coordinator.md) 在 `MINE_CLEARING` 結束時呼叫：

1. 以 `landing.laneCenter` 和 `zone.heading` 建座標系
2. 找展開線上的 LST（Ship 型別、非 RORO、非 Barge、非 Type 082，見 `isLST`）
3. 保持隊形，整體沿進場方位平移，讓隊形縱深中心落在 `launchStationNearNm ~ launchStationFarNm` 的正中
4. 設航點與 `lst.speed`，並把站位記到 `zoneState.launchStations`（[acvWave](acvWave.md) 等船到站才放車）
5. SAG 沿 `to.amphibiousVehicleStagingArea` 航行；快轉時直接瞬移並排陣型

隊形縱深大於就位帶寬度時回 FAIL（`formation_exceeds_station_band`），**不改任何航線**，階段停在 `MINE_CLEARING`，下個 tick 重試。

### 為什麼 082 與 RORO 不跟著走？

Type 082 在反水雷階段已經 RTB，RORO 與駁船要留在展開線等 [adminOffloading](adminOffloading.md)。`isLST` 因此用名稱與 DBID 排除它們。

### 為什麼先掃雷再移 LST？

通道的橫向位置取自展開線上 LST 之間的空隙（`findDeployLineLSTLaterals`，由 [mineClearing](mineClearing.md) 呼叫），讓通道不穿過船體。LST 一旦前進，這個參考就變了，所以順序是先算通道、掃完、再移 LST。

---

## 日誌與回傳值

`moveToHoldingAreas` 用單一 `LogFormat.report` 收集艦船與 SAG 兩段結果，回傳值由 `LogFormat.hasFailure(results)` 從結果推導，不另外維護旗標。回傳 `true` 表示命令全部發出，不代表艦已到位。每艘艦的待命點以 GUID 存進 `zoneState.holdingStations`；到位判斷在 `findArrivedFleet`：還活著的艦都在 `holding.arrivalNm` 內就算到齊，或第一艘到達後過了 `holding.timeoutSec` 就不等落後的艦。沉沒的艦由 `TrackedUnits.remove` 從表中移除，不會被等。

```
[shipMovement] operation=Taoyuan: Move to holding areas unmatched=1 | total=2 ok=2
  [OK]   ship="Type 075 #1" dbid=3556 dest=type075 index=1
  [OK]   sag="SAG Alpha" action=course_set positioned=3 skipped=0
```

`buildHoldingPositions` 的前置計算失敗屬於單筆事件，走 `LogFormat.line` 直接送 error sink，並回傳 `false`。

---

## 公開 API

| 函式 | 說明 |
|---|---|
| `buildHoldingPositions(zones, formation, calculationResult)` | 預算所有作戰區的等待位置 |
| `moveToHoldingAreas(zone, calculationResult, filteredUnits, amphibOps)` | 單一作戰區的艦隊與 SAG 移動 |
| `moveToLaunchStations(amphibOps, zone, zoneState, units)` | LST 與 SAG 就位，各 LST 的站位記到 `zoneState.launchStations`；任一失敗回 `false` |
| `findDeployLineLSTLaterals(zone, frame, units)` | 展開線 LST 的橫向位置，供 [mineClearing](mineClearing.md) 排通道 |

---

## 設定

| 路徑 | 用途 |
|---|---|
| `config.red.amphibOps.formation` | `deployLineSetbackNm`、`horizontalDistanceNm`、`verticalDistanceNm`、`rowBearingOffset`、`shipSpeedKt`、`holding` |
| `config.red.amphibOps.zones[].landing.laneCenter` | 編隊左右置中的基準點 |
| `config.red.amphibOps.zones[].fleet` | `stagingArea`、`groups[]`（起點與各型艦數 `shipCounts`） |
| `config.red.amphibOps.zones[].sags[]` | SAG 群組名稱、`to.holdingArea`、`to.amphibiousVehicleStagingArea` |
| `config.red.amphibOps.route.launchStationNearNm`、`launchStationFarNm` | LST 就位帶 |
| `config.red.amphibOps.zones[].landing.lst.speed` | LST 前進到就位帶的速度 |

---

## 相關模組

- [amphibiousLogistics](amphibiousLogistics.md) — 艦隊到位後的貨物裝載
- [mineClearing](mineClearing.md) — 用 `findDeployLineLSTLaterals` 排通道，掃完才輪到 LST 就位
- [debugFlow](debugFlow.md) — 快轉時改為瞬移
- [系統架構](README.md)
