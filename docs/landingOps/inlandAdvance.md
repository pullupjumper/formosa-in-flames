# inlandAdvance — 越過雷區與開往機場

> 原始碼：`src/modules/landingOps/inlandAdvance.lua`

**職責**：灘際通道 `open` 後，把停好的 ZBD/ZTD（含破障車）送過陸上雷區，到了雷區後停車格就繼續開往本 zone 的機場。衝鋒舟、氣墊船不動。

---

## 概述

[coordinator](coordinator.md) 從 `BOAT_ASSAULT` 起每 tick 呼叫 `InlandAdvance.update(amphibOps, zone, zoneState)`，只處理 `open` 的灘際通道（通道怎麼變成 `open` 見 [obstacleClearing](obstacleClearing.md)）。每條通道依序做兩件事：

1. **開往機場**：雷區後停車格上的車開往機場，空出停車格。
2. **越過雷區**：停車位上的車補進剛空出的停車格。

先開拔再補位，所以同一 tick 內縱隊就會往前流動。車輛用三張停車表記位置，都經 `Lanes.setSlotHolder`／`Lanes.removeSlotHolder` 寫入：

| 停車表 | 位置 |
|---|---|
| `zoneState.parkingSlots` | 雷區前的停車位，第 1 格在 E_lane |
| `zoneState.rallySlots` | 雷區後的停車列 |
| `zoneState.objectiveSlots` | 機場的目標格。有記錄就代表已經派出，不會重下命令 |

---

## 越過雷區

已停好的 ZBD/ZTD 依排隊順序開到雷區後的停車列，排頭停最深處，航線為 `E_lane → 停車格`。

清除完的通道整條都能停車。雷區後的停車列滿了，後面的車接著往回停進已排除的雷區，最後一格離 E_lane 至少一個間距（E_lane 是破障車的格子）。還在路上的車到格子後，下一個 tick 跟上。

---

## 開往機場

ZBD/ZTD 到了自己的雷區後停車格，就立刻開往機場，不等行政下卸或任何 zone 階段。停在已排除雷區裡的停車格也一樣。

- **中心路線**（整個 zone 共用，每 tick 算一次）：`[起點, ...inlandRoute 路點, 目標]`。起點是雷區後停車列深度、橫向 0 的點。目標是 `air.transportHelicopter.zone`（機降區）所有參考點的平均位置，不一定在登陸方向正前方。目標區抓不到參考點時，這個 zone 不開拔，log 記一筆 `WARN no_airfield_reference_points`。
- **平行縱隊**：每條灘際通道把中心路線向右平移自己的橫向位置（`LaneGeometry.offsetPath`，量自該通道 `rallyPoint` 的橫向距離）。左邊的通道走左邊，右邊的走右邊，縱隊並排前進，不會併成一條。轉彎處沿角平分線平移，倍率上限 2，避免急彎把點甩太遠。
- **目標格**：通道平移後路線的終點是目標格 1，之後每格沿最後一段往回退 `route.queueSpacingM`，沒有格數上限（`RoutePlanner.buildObjectiveSlotPoint`）。

---

## 設定

| 路徑 | 用途 |
|---|---|
| `landMine.exitMarginM` | 雷區後緣到停車列 |
| `zones[].landing.beachheadVehicles` | 推算雷區後停車列長度：每條灘際通道停 ⌈車數 ÷ 灘際通道數⌉ 台，間距 `route.queueSpacingM` |
| `zones[].landing.inlandRoute` | 選填。紅方參考點名稱，依行進順序列出，是雷區後停車列到機場之間的路點；沒設就走直線 |
| `zones[].air.transportHelicopter.zone` | 機場目標：開往這個機降區參考點的平均位置 |

---

## 相關模組

- [obstacleClearing](obstacleClearing.md) — 通道何時變成 `open`
- [acvWave](acvWave.md) — 破障車與一般 ACV 停進停車位
- [routePlanner](routePlanner.md)、[laneGeometry](laneGeometry.md) — 停車格位置與路線平移
- [trackedUnits](trackedUnits.md) — 被擊殺的車從停車表刪掉
- [系統架構](README.md)
