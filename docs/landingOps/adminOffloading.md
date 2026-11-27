# adminOffloading — 行政下卸作業

> 原始碼：`src/modules/landingOps/adminOffloading/`
>
> | 檔案 | 內容 |
> |---|---|
> | `init.lua` | 對外入口 `update`、每輪 context、每組步驟順序、損失時中止 |
> | `queries.lua` | 選灘線窗口、算停泊點與航線、找單位／灘線／泊位（只讀，不動遊戲） |
> | `steps.lua` | 駁船、RORO 佇列、下卸這三類會動到遊戲的步驟 |

**職責**：灘頭建立後，讓駁船與 RORO 停進已破好的灘際通道，經浮橋把車輛下卸到灘頭

---

## 概述

行政下卸是登陸作戰的最後階段。駁船（Barge）與 RORO 沿已掃過的水際通道開進灘際通道，停在離岸固定距離，浮橋跨過障礙帶與地雷區，RORO 的車輛因此直接生成在地雷區之後（駁船通道的 `exitPoint`），再開向內陸的行政集結列。

模組只有一個對外入口：[coordinator](coordinator.md) 在 `WAITING_ADMIN_OFFLOADING` 階段每個 tick 呼叫 `AdminOffloading.update`（先過泛水出發線清空的閘門）。所有進度存在 `zoneState.adminOffloading`（`SBJ__AdminOffloadingState`），每個 tick 都可重跑，存檔讀檔後接著做。沒有 CMO 事件參與。

位置全部用 [laneGeometry](laneGeometry.md) 的 lane 座標：原點 `landing.laneCenter`、方位 `zone.heading`，`alongM` 負值是外海。

---

## 資料

```mermaid
flowchart TD
    S["SBJ__AdminOffloadingState<br/>isAborted, groups"] --> G["SBJ__OffloadGroup<br/>waterLaneId, bargeLaneId, bargeGuid,<br/>phase, bridgeGuid,<br/>activeBerth, rallyLanes"]
    G --> B1["SBJ__RoroBerth（左）<br/>beachLaneId, queue, parkedAt"]
    G --> B2["SBJ__RoroBerth（右）"]
    G --> R["SBJ__RallyLaneEntry ×3<br/>beachLaneId, sentCount"]
```

- 一組（offload group）= 1 艘駁船 + 2 個 RORO 泊位，用**同一條水際通道內相鄰的 3 條灘際通道**：駁船在中間，RORO 泊位在左右
- 每條水際通道最多一組；組數 = min(可用駁船數, 有合格窗口的水際通道數)
- 泊位的 `queue` 是 RORO GUID 陣列（最前面的在 1），`parkedAt` 是最前面那艘停妥的模擬時間（秒），沒停妥時為 `nil`
- 組的 `phase` 只會往前走：`SAILING`（駁船航行中）→ `PARKED`（駁船停妥，等浮橋）→ `BRIDGED`（浮橋生成，可以卸載）。浮橋生成失敗時停在 `PARKED`，下個 tick 重試
- 組的 `activeBerth`（1 或 2）是目前佔用駁船甲板的泊位，甲板空著時為 `nil`
- 組的 `rallyLanes` 是 3 筆 `SBJ__RallyLaneEntry`，依序為左泊位通道、駁船通道、右泊位通道。車輛照這個順序輪流分配，`sentCount` 是該通道已送出的車數，決定下一輛車的集結位置
- `isAborted` 一旦為 `true` 不再改回

---

## 每個 tick 做什麼

依序：

1. **停擺檢查**：組內任何船（駁船、排隊中的 RORO）或浮橋被摧毀或查無此單位，`isAborted = true`，其餘組內船全部原地停住，記 WARN，`update` 回 `true`，coordinator 把階段轉 `COMPLETED`。已經 `RTB` 的 RORO 不在組內，不算
2. **編組**：在 `holdingAreas.deployLine` 內、尚未編組的駁船，各取第一條還沒有組、且有合格窗口的水際通道
3. **RORO 入隊**：在展開線內、載有貨物、尚未入隊的 RORO，加入全部組中**最短**的隊列（同長時第一組、左泊位優先）。貨艙已空的 RORO 永遠不會入隊
4. **每組**：駁船到達就停住並架浮橋；停住到達的 RORO、空的最前面 RORO 返航並讓後面遞補；再由**一個**泊位下卸

### 窗口怎麼選？

`selectWindow` 看水際通道的 3 條相鄰灘際通道，三條 `phase` 都要是 `OPEN`。多個窗口都合格時，取中間那條離水際通道中心（`launchPoint` 的橫向位置）最近的；差距在 1 公尺內視為平手，取較小的索引。

### 停泊點與航線

| 對象 | 停泊點（離 `laneCenter` 的 alongM、所在通道的橫向位置） |
|---|---|
| 駁船 | `-bargeStandoffM`（500 m），中間通道 |
| 浮橋 | `-bridgeStandoffM`（250 m），中間通道，駁船停好後才生成，只生成一次 |
| RORO 隊列第 k 位 | `-(bargeStandoffM + (k-1) × roroQueueSpacingM)`，左或右通道 |

船不走直線，航線固定為 `deployPoint → launchPoint → assaultPoint → 灘際通道 assaultPoint → 停泊點`，速度 `landing.lst.speed`。

### 隊列遞補

最前面的 RORO 貨艙空了：`RTB(true)`、移出隊列，後面每艘往前一位。CMO 會丟掉已到的航點，所以：

- 還在航行的船：只換掉 `unit.course` 的**最後一個航點**
- 已停住的船（航線是空的）：取消 `holdposition`，航線設為只有新停泊點

### 下卸

駁船甲板一次只通過一輛車的寬度，所以兩側各可繫泊一艘 RORO，卻**同一時間只有一艘下卸**。下卸的條件：駁船已停、浮橋存在、該泊位最前面的 RORO 已停。

輪替規則（`activeBerth`）：

- 甲板空著時，從「最前面 RORO 已停妥且載有貨物」的泊位挑一個；兩邊都合格就挑 `parkedAt` 較早的（等較久的），同時就左泊位（1）
- 被挑中的 RORO 每個 tick 從貨艙取最多 `roroBatchSize` 輛，一直卸到貨艙空，期間另一邊的 RORO 只等待
- 貨艙空了：`RTB(true)`、移出隊列、後面遞補、清掉 `activeBerth`，**同一個 tick** 再挑另一邊，甲板不閒置
- 非使用中泊位的最前面 RORO 若貨艙是空的（資料異常），照樣返航並遞補

每輛車先 `AddUnit` 成功才 `deleteUnitCargo`（生成失敗貨物不會丟，下個 tick 重試）：

- 貨物 `Type == 2` 生成 `Ground unit`，其餘當 `Facility`
- 兩側 RORO 的車輛一律生成在**駁船通道的 `exitPoint`**（浮橋跨過障礙帶與地雷區之後）。浮橋單位本身仍在 `-bridgeStandoffM`，是安全檢查的目標
- 集結列依序輪流分配給組內 3 條通道（左、駁船、右）：第 n 輛車（從 0 起算）去第 `n mod 3` 條。航線為 `該通道 exitPoint → 該通道行政集結點`
- 行政集結點：取該通道 ACV 集結列的 `rallyPoint` 投影，沿通道再往內陸 `k × route.queueSpacingM`（k 是這條通道第 k 輛行政車，`rallyLanes[i].sentCount` 記數），所以不佔用 ACV 的集結位

**吞吐量**：一組每個 tick 最多卸 `roroBatchSize` 輛，不論兩側有幾艘 RORO；增加 RORO 只縮短換船空檔，不提高每組速率。要提高速率，加組（更多水際通道與駁船）。

---

## 公開 API

| 函式 | 說明 |
|---|---|
| `update(amphibOps, zone, zoneState, params)` | `params` 為 `{ ships, currentTime }`（`currentTime` 用來蓋 `parkedAt`）。執行一個 tick；回 `true` 表示已停擺。沒有通道規劃（`zoneState.lanes`）時回 `false`，不組任何群組 |

編組、窗口、停泊點與下卸都是私有函式，行為經 `update` 驗證。

---

## 設定

| 路徑 | 用途 |
|---|---|
| `config.red.amphibOps.adminOffloading.roroBatchSize` | 每組每 tick 最多下卸的車輛數 |
| `...adminOffloading.bargeStandoffM` | 駁船停泊離岸距離，也是 RORO 第 1 位 |
| `...adminOffloading.bridgeStandoffM` | 浮橋離岸距離 |
| `...adminOffloading.roroQueueSpacingM` | RORO 隊列間距 |
| `...adminOffloading.shipArrivalNm` | 離停泊點小於此值算到達 |
| `config.red.amphibOps.route.queueSpacingM` | 行政集結列的車距 |
| `zones[].landing.lst.speed` | 船速 |
| `constants.PLATFORMS.BRIDGE` | 浮橋設施 DBID |

---

## 相關模組

- [acvWave](acvWave.md) — 前置：灘頭由 ACV 建立
- [obstacleClearing](obstacleClearing.md) — 灘際通道到 `OPEN` 的流程
- [laneGeometry](laneGeometry.md) — lane 座標
- [coordinator](coordinator.md) — 每 tick 的呼叫時機
- [系統架構](README.md)
