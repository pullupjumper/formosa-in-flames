# breacher — 破障車、陸上雷區與越過雷區

> 原始碼：`src/modules/landingOps/acvWave.lua`（破障車）、`src/modules/landingOps/obstacleClearing.lua`（通道破障、排雷）、`src/modules/landingOps/inlandAdvance.lua`

**職責**：在船上標記破障車，推進每條灘際通道（衝鋒舟或破障車破障、破障車排除陸上雷區），通道全開後把整列車隊送過雷區。

---

## 概述

CMO 只有水雷，沒有反裝甲地雷。陸上雷區用藍方參考點畫的多邊形（`landing.landMinefieldArea`）表示，位置在障礙範圍後方。雷區不畫在地圖上，只存在每條灘際通道的 `phase` 裡。

每條灘際通道的進度只會往前走：

```mermaid
stateDiagram-v2
    blocked --> obstacleCleared: 衝鋒舟或破障車在 S_lane 待滿 obstacle.clearSec
    obstacleCleared --> open: 破障車在雷區前緣待滿 landMine.clearSec
    blocked --> sealed: 破障車全滅
    obstacleCleared --> sealed: 破障車全滅
```

`sealed` 是終點。車隊留在雷區前緣承受敵火，新上岸的車改走其他通道。

---

## 流程

1. **標記**（`MINE_CLEARING` 結束、配對衝鋒舟時）：`assignSeats` 為每條灘際通道配 `landMine.breachersPerLane` 個名額，選左右位置最近、艙內還有 ZBD-05 的船。記在 `zoneState.breacherSeats[shipGuid]`。沒配到名額的通道直接 `sealed`。
2. **船沉了**：`TrackedUnits.remove` 刪掉該船的名額。不補位。
3. **下水**：船放車時，`AcvWave.release` 先放破障車（名稱 `ZBD-05-BREACH`），不受波次配額限制。破障車佔該通道前幾格停車位（第 1 格在 E_lane，即雷區前緣）。通道還是 `blocked` 時，先停在 S_lane 破障。
   - **破障車先走**：一條通道的破障車名額還在任何一艘活著的船上時，這條通道不收其他車（`RoutePlanner.findLanesAwaitingBreachers`）。一般 ACV 和氣墊船只會選別條通道。如果整個 zone 都沒有通道可以進，船會把 ACV 留在艙內（`isPaused`），等下一次觸發再放。載破障車的船沉了，名額跟著消失，通道就不用再等。
4. **破障、排雷**（`ObstacleClearing.update`，從 `BOAT_ASSAULT` 起每 tick）：每條通道各自計時，只在有人在場時走，沒人在場就歸零。破障時，在場指這條通道已登岸的衝鋒舟，或停在 S_lane 的破障車。排雷時，在場指停在雷區前緣的破障車。舟卡在海上的通道不影響別條，改等破障車上岸破障。
5. **越過雷區**（`InlandAdvance.update`）：通道 `open` 後，已停好的 ZBD/ZTD 依排隊順序開到雷區後的停車列（`zoneState.rallySlots`），排頭停最深處，航線為 `E_lane → 停車格`。清除完的通道整條都能停車：雷區後的停車列滿了，後面的車接著往回停進已排除的雷區，最後一格離 E_lane 至少一個間距（E_lane 是破障車的格子）。還在路上的車到格子後下一個 tick 跟上。衝鋒舟、氣墊船不動。

---

## 設定

| 路徑 | 用途 |
|---|---|
| `landMine.breachersPerLane` | 每條通道的破障車數 |
| `landMine.clearSec` | 排雷秒數 |
| `landMine.frontStandoffM` | E_lane 離雷區前緣 |
| `landMine.exitMarginM` | 雷區後緣到停車列 |
| `zones[].landing.beachheadVehicles` | 推算雷區後停車列長度：每條灘際通道停 ⌈車數 ÷ 灘際通道數⌉ 台，間距 `route.queueSpacingM` |
| `zones[].landing.landMinefieldArea` | 陸上雷區（藍方參考點） |
| `obstacle.clearSec` | 破障車破障也用這個秒數 |
