# obstacleClearing — 岸上障礙方塊

> 原始碼：`src/modules/landingOps/obstacleClearing.lua`

**職責**：鋪設障礙方塊、清掉一條通道的方塊，並回報有沒有通道已經破好。每條通道何時破障由 [breacher](breacher.md) 的 `Breacher.update` 決定。

---

## 概述

CMO 沒有破障機制，所以用「障礙方塊」表示。玩家事先在 control panel 的藍方參考點畫出障礙範圍（`landing.obstacleArea`），一定畫在預定登陸點，用來阻止敵方裝甲車輛前進；灘際通道就是為了穿越這片障礙。方塊只存在 state 裡（`zoneState.obstacle.cells`），不畫在 CMO 地圖上。

方塊的鋪設與碰撞判斷見 [laneGeometry](laneGeometry.md)。每塊方塊有兩種狀態（`constants.OBSTACLE_CELL_STATES`）：`intact`、`cleared`。清掉的方塊會記下所屬灘際通道 `beachLaneId`。

---

## 流程

1. `buildCells`（`MINE_CLEARING` 結束、進 `BOAT_ASSAULT` 時）：以 `obstacle.cellSizeM` 鋪滿障礙範圍，全部 `intact`。沒有 `zoneState.lanes` 時回 `false`。
2. 每條通道各自計時（`Breacher.update`）：這條通道已登岸的衝鋒舟，或它的破障車停在 S_lane，就開始計時。沒人在場就歸零。待滿 `obstacle.clearSec` 就呼叫 `clearLane`。快轉 `OBSTACLE_CLEARING` 時不用等。
3. `clearLane`：把通道內陸線（A_lane 到 E_lane）碰到的方塊設為 `cleared`，通道 `phase` 從 `blocked` 改成 `obstacleCleared`。已封死的通道維持 `sealed`。
4. `hasClearedLane`：有任何一條通道是 `obstacleCleared` 或 `open` 就回 `true`。[coordinator](coordinator.md) 用它從 `OBSTACLE_CLEARING` 進到 `ASSAULT_LANDING`。

### 為什麼每條通道各自計時？

只要一艘舟卡住（例如 out of comms 停在半路），整區一起計時就會一直等下去。破障車要到 `ASSAULT_LANDING` 才下水，也救不了。各自計時後，卡住的舟只拖住自己那一條，那一條改等它的破障車。晚到的舟到岸後，一樣會幫自己那條通道計時。

### 為什麼只標通道內陸線碰到的方塊？

一條通道只需要通過自己的那條線，不需要清掉整片障礙。兩棲車與氣墊船的航線會再用 `isRouteClear` 檢查一次，碰到任何非 `cleared` 的方塊就換通道。

---

## 公開 API

| 函式 | 說明 |
|---|---|
| `buildCells(amphibOps, zone, zoneState)` | 鋪方塊；沒有通道回 `false` |
| `clearLane(zoneState, beachLane)` | 清掉一條通道的方塊並改 `phase` |
| `hasClearedLane(zoneState)` | 有通道已破好回 `true` |

---

## 設定

| 路徑 | 用途 |
|---|---|
| `obstacle.cellSizeM` | 方塊邊長 |
| `obstacle.clearSec` | 破障耗時 |
| `zones[].landing.obstacleArea` | 障礙範圍（藍方參考點） |

---

## 相關模組

- [assaultBoat](assaultBoat.md) — 提供登岸的舟
- [laneGeometry](laneGeometry.md) — 方塊與碰撞
- [acvWave](acvWave.md)、[hovercraft](hovercraft.md) — 下一階段使用 cleared 通道
- [系統架構](README.md)
