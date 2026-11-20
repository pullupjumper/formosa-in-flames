# assaultBoat — 衝鋒舟

> 原始碼：`src/modules/landingOps/assaultBoat.lua`

**職責**：把衝鋒舟與灘際通道配對、在載艦進入泛水區時放出、追蹤到達與損失

---

## 概述

衝鋒舟對應原文圖 37 的第一波（先遣突擊群），任務是先上岸破障（見 [obstacleClearing](obstacleClearing.md)）。Type 072A、072III 每艘搭載 2 艘（`DBID = PLATFORMS.ASSAULT_BOAT`）。

```mermaid
flowchart TD
    PAIR["pairBoats"] --> LAUNCH["launchBoats"] --> UPDATE["updateBoats"]
```

- `pairBoats`：`MINE_CLEARING` 結束那一 tick 算一次
- `launchBoats`、`updateBoats`：從 `BOAT_ASSAULT` 起每 tick 呼叫，換階段後也繼續，晚放的舟照樣出發
- 第一艘舟登岸，區就進 `OBSTACLE_CLEARING`。不等其他舟

每艘衝鋒舟的狀態記在 `zoneState.boats[guid]`（`SBJ__AssaultBoatState`）：`pending` → `launched` → `arrived`。被擊殺的舟整筆刪掉（擊殺事件或輪詢查不到），不留狀態，見 [trackedUnits](trackedUnits.md)。

---

## 配對

1. 找展開線上的 072A／072III，取各艘艙內的衝鋒舟，依載艦橫向位置排序（`findCarriers`）
2. `selectBoats`：先取每艘的第一艘舟，不夠灘際通道再取第二艘舟；某一輪超過所需數量時用 `selectEvenly` 在左右均勻挑選
3. `selectBeachLanes`：舟比通道少時要丟掉最外側的通道。比較「丟左側」與「丟右側」兩種保留方式的橫向位移總和，取較小者
4. 舟與通道依橫向順序一對一配對

舟不足時只記 WARN（`boats_short`），沒配到舟的灘際通道之後不會破障，也就**不會 cleared，不能走**。配對函式永遠回 `true`，沒有舟的區沒有東西可放。

### 為什麼丟外側而不是隨機？

未配對的通道會變成死路，丟在同一側最外側，其餘通道連續配對，航線最短。例如第二組獵雷艦開滿 16 條通道但只有 12 艘舟，就丟最外側的 4 條。

---

## 放出與到達

`launchBoats` 對 `pending` 的舟，載艦進入 `zone.landing.acv.area` 且舟 `readytime_v == 0` 才放：

1. `RoutePlanner.reserveBoatCourse` 算航線並預約 S_lane 的停車位（走配對的灘際通道，見 [routePlanner](routePlanner.md)）
2. 在 A_lane → S_lane 這段的 `formation.assaultBoatBrakeFraction` 處插入減速點，`desiredSpeed = formation.assaultBoatBrakeSpeed`。舟在減速點後慢下來，停得比較靠近 S_lane，`updateBoats` 才判得到「到位」，這條通道才開始破障計時
3. `boat.course = 航線`，`manualSpeed = formation.assaultBoatSpeed`，再 `boat:Launch(true)` — **先 course 再 Launch**
4. 狀態改 `launched`，記 `finalPoint`（S_lane）

`launchBoats` 和 `updateBoats` 查不到舟就整筆刪掉。`updateBoats` 判斷：離 `finalPoint` 小於 `formation.assaultBoatArrivalNm` → `arrived`。舟減速後常停在 S_lane 前幾百公尺，所以比其他單位共用的 `route.arrivalNm` 寬。`arrived` 不會退回去。

`estimateShoreArrival` 估最後一艘 `pending` 舟到 S_lane 的時間，給 [heliWave](heliWave.md) 倒推放飛時間。和 `launchBoats` 用同一條放出規則：

- 載艦已在 `landing.acv.area` 內：現在放，從載艦位置跑到 S_lane。
- 不在區內：假設載艦先以 `formation.shipSpeed` 航到就位帶外緣（`launchStationFarNm`）再放；已比外緣靠岸就原地放。
- 沒有 `pending` 的舟：回傳現在。

`findLandedLaneIdSet` 回傳「舟已到達且仍存活」的灘際通道（查不到的舟同樣刪掉），`Breacher.update` 用它判斷哪些通道有舟在場、可以計時破障（見 [breacher](breacher.md)）。

---

## 公開 API

| 函式 | 說明 |
|---|---|
| `pairBoats(zone, zoneState, ships)` | 配對並寫入 `zoneState.boats` |
| `launchBoats(amphibOps, zone, zoneState)` | 放出已配對的舟 |
| `updateBoats(amphibOps, zoneState)` | 把到 S_lane 的舟標成 `arrived` |
| `estimateShoreArrival(amphibOps, zone, zoneState, currentTime)` | 估最後一艘 `pending` 舟到岸的時間 |
| `findLandedLaneIdSet(zoneState)` | 已登岸且存活的舟所在的灘際通道 |

---

## 設定

| 路徑 | 用途 |
|---|---|
| `formation.assaultBoatSpeed` | 衝鋒舟速度 |
| `formation.assaultBoatBrakeSpeed` | 減速點到 S_lane 的速度（節） |
| `formation.assaultBoatBrakeFraction` | 減速點在 A_lane（0）到 S_lane（1）之間的位置 |
| `formation.assaultBoatArrivalNm` | 到岸判斷 |
| `route.launchStationFarNm`、`shoreStandoffM`、`formation.shipSpeed` | 估到岸時間 |
| `zones[].landing.acv.area` | 載艦進入此區才放出 |

---

## 相關模組

- [mineClearing](mineClearing.md) — 前置：通道已掃出
- [obstacleClearing](obstacleClearing.md) — 下一階段
- [routePlanner](routePlanner.md) — 航線
- [系統架構](README.md)
