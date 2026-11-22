# acvWave — 兩棲車存活上限與分波

> 原始碼：`src/modules/landingOps/acvWave.lua`

**職責**：兩棲車（ZBD-05、ZTD-05）的所有細節：哪艘船可以放、車種、貨艙、生成、航線；限制每區同時存活數並以波次釋放；決定氣墊船何時可以出發

---

## 概述

不加控制時，渡輪一次載 56+56 輛，桃園第 2 次釋放就超過一個旅（224 輛），之後仍持續放出。acvWave 規定**每區每車種**（ZBD-05、ZTD-05 各自計算）同時存活數不超過該區的 `capacity`（旅級 112，Penghu 營級 28）。

額度以已放出的車輛 GUID 計算：存活數 = 仍存在的 GUID 數（航行途中也算）。被擊殺的車由 [trackedUnits](trackedUnits.md) 刪掉（擊殺事件，或計算時第一次查不到）。GUID 存在 `zoneState.acv.guids`，暫停時間存在 `zoneState.acv.pausedAt`（型別見 `schema.lua` 的 `SBJ__AcvState`）。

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

事件腳本 `launchACV.lua` 經門面 `LandingOps.launchACV` 呼叫 `launchFromShip(amphibOps, zoneStates, ship)`：

- 只處理渡輪或 LST（071／072／073 或名稱為 Ferry，`isFerryOrLST`），且船所在作戰區（以 `landing.acv.area` 判斷，`getShipZone`）已到 `ASSAULT_LANDING` 之後
- `release` 回 `isEmpty`（艙內沒有 ZBD/ZTD，如 071）：船掛回基地並 RTB
- `release` 回 `isPaused`（額度為 0）：船留在泛水出發線等下一波，不 RTB

`hasUnreleasedACV` 用同一個 `isFerryOrLST` 判斷哪些船算數，再用 `hasCargo` 看船上還有沒有 ACV。[coordinator](coordinator.md) 用它決定灘頭與行政下卸能不能開始。

---

## 放出兩棲車

`launchFromShip` 通過檢查後呼叫 `release(amphibOps, zone, zoneState, ship)`。一次最多放 `acvWave.launchBatchSize` 輛，額度由 `getQuota` 算出，不離開本模組。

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

- `isEmpty`：由 `launchFromShip` 讓船掛回基地並 RTB
- `isPaused`：船留在泛水出發線，等 [acvWave](acvWave.md) 補下一波
- 一般情況：`removeCargoByPriority` 依 `ACV_TYPES` 的順序（ZBD-05、ZTD-05）分配，每型最多取自己剩餘額度，再逐輛 `createSingleACV`，遇到第一個失敗即停

單輛生成後設 `throttle = "Full"` 與關閉自動迴避，航線見下節。

### 航線

ACV 的航線要走已掃出的通道：`buildACVRouter` 對每輛新生成的車呼叫 `RoutePlanner.reserveCourse`，同時用 `addACV` 登記，所以同一 tick 內後處理的船自然拿到較少額度。沒有可用通道時退回 `zone.landing.acv.destination` 並記 WARN。

`Launch ACV` 報告的標題帶 `zone=` 與 `ship=`，每個 OK 列帶新車的 `guid`，以及排到通道時的 `beachLane` 與 `slot`（退回 destination 的車沒有這兩欄）。不再記經緯度。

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
| `launchFromShip(amphibOps, zoneStates, ship)` | 船觸發時判斷能不能放，放一批 ACV；空船回港 |
| `hasUnreleasedACV(zone, ships)` | ACV 區內是否還有渡輪或 LST 載著 ACV |
| `release(amphibOps, zone, zoneState, ship)` | 在額度內從船上放一批兩棲車並排航線 |
| `hasCargo(ship)` | 船上是否還有 ZBD/ZTD |
| `ACV_TYPES` | 車種清單（名稱、DBID、額度 key） |
| `getQuota(zoneState, config, currentTime)` | 各車種剩餘額度（key 為 `zbd05`、`ztd05`） |
| `isFirstWaveFull(zoneState, config, currentTime)` | 氣墊船是否可放行 |
| `buildZoneWaveConfig(waveConfig, zone)` | 共用參數加上該區的 `capacity` |
| `addACV(zoneState, key, guid)` | 登記新放出的車 |

---

## 設定

`zones[i].landing.acv.area` 判斷船屬於哪一區，`zones[i].movement.baseGUID` 是空船掛回的基地。

上限依作戰區規模各自設定：`zones[i].landing.acv.capacity`（Taoyuan、Sishu 各 112，Penghu 營級 28）。呼叫端用 `buildZoneWaveConfig(waveConfig, zone)` 把它併入共用參數。

`config.red.amphibOps.acvWave`（各區共用）：

| 欄位 | 用途 |
|---|---|
| `lossRatio` | 戰損比例，觸發補波 |
| `holdSec` | 暫停逾時補波 |
| `hovercraftWaitSec` | 氣墊船等第一波放滿的上限 |

---

## 相關模組

- [amphibiousLogistics](amphibiousLogistics.md) — `removeCargo`
- [routePlanner](routePlanner.md) — `reserveCourse`
- [hovercraft](hovercraft.md) — 受 `isFirstWaveFull` 限制
- [assaultTimeline](assaultTimeline.md) — 各區預計波次
- [系統架構](README.md)
