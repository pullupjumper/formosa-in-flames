# acvWave — 兩棲車存活上限與分波

> 原始碼：`src/modules/landingOps/acvWave.lua`

**職責**：兩棲車（ZBD-05、ZTD-05）的所有細節：哪艘船可以放、車種、貨艙、生成、航線；限制每區同時存活數並以波次釋放；決定氣墊船何時可以出發

---

## 概述

不加控制時，渡輪一次載 56+56 輛，桃園第 2 次釋放就超過一個旅（224 輛），之後仍持續放出。acvWave 規定**每區每車種**（ZBD-05、ZTD-05 各自計算）同時存活數不超過該區的 `capacity`（旅級 112，Penghu 營級 28）。

額度以已放出的車輛 GUID 計算：存活數 = 仍存在的 GUID 數（航行途中也算）。被擊殺的車由 [trackedUnits](trackedUnits.md) 刪掉（擊殺事件，或計算時第一次查不到）。GUID 存在 `zoneState.acvWave.guids`，暫停時間存在 `zoneState.acvWave.pausedAt`（型別見 `schema.lua` 的 `SBJ__ACVWaveState`）。

---

## 額度與暫停

- 額度 = `capacity - 存活數`，不為負
- 額度算到 0 時記下暫停時間，之後固定回 0
- 暫停中符合任一條件就恢復並補到上限：
  - 戰損：存活數降到 `capacity × (1 - lossRatio)` 以下
  - 逾時：距離暫停達 `holdSec`

同一 tick 內多艘船共用額度：`addACV` 在每輛車放出時立刻登記，先處理的船先拿，後面的船額度自然變少。

### 為什麼 holdSec 不能太短？

逾時不應小於兩棲車抵達灘頭的時間（泛水出發線距岸 2～4 nm、約 8 kt，約 15～30 分鐘）。太短的話前一波還在海上就補下一波，等於沒有上限。

---

## 哪艘船可以放

[coordinator](coordinator.md) 在區域進入 `ASSAULT_LANDING` 之後（含行政下卸與完成），每 tick 呼叫 `update(amphibOps, zone, zoneState, params)`，在 `stepHovercraft` 之前：

- `findLaunchShips` 只挑渡輪或 LST（071／072／073 或名稱為 Ferry，`isFerryOrLST`），且在 `zoneState.launchStations` 有泛水站位的船。站位由 [shipMovement](shipMovement.md) 的 `moveToLaunchStations` 記錄
- 跟 RORO 一樣，船要走完自己的航線、離站位小於 `acvWave.shipArrivalNm` 才算到達。到達後原地停住（清航線、速度 0、`holdposition`），再放一批。還在路上的船不放車
- `release` 回 `isEmpty`（艙內沒有 ZBD/ZTD，如 071）：船掛回基地並 RTB
- `release` 回 `isPaused`（額度為 0）：船停在站位等下一波，不 RTB

`hasUnreleasedACV` 用同一個 `findLaunchShips` 判斷哪些船算數（還在路上的也算），再用 `hasCargo` 看船上還有沒有 ACV。[coordinator](coordinator.md) 用它決定灘頭與行政下卸能不能開始。

---

## 放出兩棲車

`update` 對每艘船呼叫 `release(amphibOps, zone, zoneState, { ship, currentTime })`。一次最多放 `acvWave.launchBatchSize` 輛，額度由 `getQuota` 算出，不離開本模組。

### 生成

```mermaid
flowchart TD
    START["release"]
    EMPTY["isEmpty"]
    PAUSED["isPaused"]
    SPAWN["刪貨、生成、排航線"]

    START -->|艙內無 ZBD/ZTD| EMPTY
    START -->|有貨但額度為 0| PAUSED
    START --> SPAWN
```

回傳 `SBJ__LaunchACVResult`（`count`、`isEmpty`、`isPaused`）；船不存在或已被摧毀時回 `nil`。

- `isEmpty`：由 `update` 讓船掛回基地並 RTB
- `isPaused`：船留在泛水出發線，等 [acvWave](acvWave.md) 補下一波
- 一般情況：`removeCargoByPriority` 依 `ACV_TYPES` 的順序（ZBD-05、ZTD-05）分配，每型最多取自己剩餘額度，再逐輛 `createSingleACV`，遇到第一個失敗即停

單輛生成後設 `throttle = "Full"` 與關閉自動迴避，航線見下節。

### 航線

ACV 的航線要走已掃出的通道：`buildACVRouter` 對每輛新生成的車呼叫 `RoutePlanner.reserveCourse`，同時用 `addACV` 登記，所以同一 tick 內後處理的船自然拿到較少額度。沒有可用通道時退回 `zone.landing.acv.destination` 並記 WARN。

`Launch ACV` 報告的標題帶 `zone=` 與 `ship=`，每個 OK 列帶新車的 `guid`，以及排到通道時的 `beachLane` 與 `slot`（退回 destination 的車沒有這兩欄）。不再記經緯度。

---

## 破障車

每條灘際通道配幾台 ZBD-05 當破障車，負責破障與排除陸上雷區（計時規則見 [obstacleClearing](obstacleClearing.md)）。

1. **標記**（`MINE_CLEARING` 結束、配對衝鋒舟時）：`assignBreacherSeats` 為每條灘際通道配 `landMine.breachersPerLane` 個名額，選左右位置最近、艙內還有 ZBD-05 的船。記在 `zoneState.breacherSeats[shipGuid]`。沒配到名額的通道直接 `sealed`。
2. **船沉了**：[trackedUnits](trackedUnits.md) 刪掉該船的名額。不補位。
3. **下水**：船放車時，`release` 先放破障車（名稱 `ZBD-05-BREACH`），不受波次配額限制。破障車記在 `zoneState.breachers`，佔該通道前幾格停車位（第 1 格在 E_lane，即雷區前緣）。通道還是 `blocked` 時，先停在 S_lane 破障；破完障，`sendBreachersToFront` 把它們送到雷區前緣排雷。
4. **破障車先走**：一條通道的破障車名額還在任何一艘活著的船上時，這條通道不收其他車（`RoutePlanner.findLanesAwaitingBreachers`）。一般 ACV 和氣墊船只會選別條通道。如果整個 zone 都沒有通道可以進，船會把 ACV 留在艙內（`isPaused`），等下一次觸發再放。載破障車的船沉了，名額跟著消失，通道就不用再等。

通道 `open` 後，破障車和一般 ACV 一起由 [inlandAdvance](inlandAdvance.md) 送過雷區、開往機場。

---

## 氣墊船放行

`isFirstWaveFull` 回傳 `true` 的條件（滿足一次即鎖定，之後恆為 `true`）：

- 每個車種的存活數都達到 `capacity`
- 或從第一次呼叫起算已超過 `hovercraftWaitSec`

等待計時從**第一次呼叫**開始（存在 `acv.waitStartedAt`），不是從階段開始。這個結果由 [coordinator](coordinator.md) 的 `stepHovercraft` 用來決定是否放氣墊船。

### 為什麼要有逾時？

兵力不足的區（例如澎湖 ZBD-05 只有 28 輛，見 [hovercraftCapacity](hovercraftCapacity.md)）永遠放不滿 112，若不加逾時，氣墊船會永遠等下去。

---

## 公開 API

| 函式 | 說明 |
|---|---|
| `update(amphibOps, zone, zoneState, params)` | 每 tick 從到站的渡輪或 LST 各放一批 ACV；空船回港 |
| `assignBreacherSeats(amphibOps, zone, zoneState, ships)` | 為每條灘際通道在船上標記破障車名額 |
| `hasLaneBreachers(zoneState, beachLaneId)` | 這條通道是否還有破障車 |
| `isBreacherAt(amphibOps, zoneState, beachLane, phase)` | 破障車是否停在 S_lane 或雷區前緣 |
| `sendBreachersToFront(amphibOps, zoneState, beachLane)` | 破完障後把破障車送到雷區前緣 |
| `hasUnreleasedACV(zoneState, ships)` | 有泛水站位的渡輪或 LST 是否還載著 ACV |
| `isFirstWaveFull(amphibOps, zone, zoneState, currentTime)` | 氣墊船是否可放行 |
| `ACV_TYPES` | 車種清單（名稱、DBID、額度 key） |

其餘函式（`release`、`getQuota`、`addACV`、`hasCargo`、`buildZoneWaveConfig`）都是模組內部函式，測試經由 `update` 驅動。

---

## 設定

`zoneState.launchStations` 判斷船屬於哪一區，`zones[i].movement.baseGUID` 是空船掛回的基地。

上限依作戰區規模各自設定：`zones[i].landing.acv.capacity`（Taoyuan、Sishu 各 112，Penghu 營級 28）。模組內部用 `buildZoneWaveConfig` 把它併入共用參數。

`config.red.amphibOps.acvWave`（各區共用）：

| 欄位 | 用途 |
|---|---|
| `lossRatio` | 戰損比例，觸發補波 |
| `holdSec` | 暫停逾時補波 |
| `hovercraftWaitSec` | 氣墊船等第一波放滿的上限 |
| `shipArrivalNm` | 登陸艦離泛水站位多近才算到達、開始放車 |

破障車名額用 `config.red.amphibOps.landMine.breachersPerLane`（每條灘際通道的破障車數）。

---

## 相關模組

- [amphibiousLogistics](amphibiousLogistics.md) — `removeCargo`
- [routePlanner](routePlanner.md) — `reserveCourse`
- [hovercraft](hovercraft.md) — 受 `isFirstWaveFull` 限制
- [obstacleClearing](obstacleClearing.md) — 破障車破障、排雷的計時
- [inlandAdvance](inlandAdvance.md) — 車隊越過雷區、開往機場
- [assaultTimeline](assaultTimeline.md) — 各區預計波次
- [系統架構](README.md)
