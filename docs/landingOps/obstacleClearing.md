# obstacleClearing — 岸上障礙方塊與陸上雷區

> 原始碼：`src/modules/landingOps/obstacleClearing.lua`

**職責**：鋪設障礙方塊、清掉一條通道的方塊，並回報有沒有通道已經破好。每條灘際通道何時破障、何時排完陸上雷區，由本模組的 `ObstacleClearing.update` 決定。

---

## 概述

CMO 沒有破障機制，所以用「障礙方塊」表示。玩家事先在 control panel 的藍方參考點畫出障礙範圍（`landing.obstacleArea`），一定畫在預定登陸點，用來阻止敵方裝甲車輛前進；灘際通道就是為了穿越這片障礙。方塊只存在 state 裡（`zoneState.obstacle.cells`），不畫在 CMO 地圖上。

方塊的鋪設與碰撞判斷見 [laneGeometry](laneGeometry.md)。每塊方塊有兩種狀態（`constants.OBSTACLE_CELL_STATES`）：`intact`、`cleared`。清掉的方塊會記下所屬灘際通道 `beachLaneId`。

CMO 也只有水雷，沒有反裝甲地雷。陸上雷區用藍方參考點畫的多邊形（`landing.landMinefieldArea`）表示，位置在障礙範圍後方。雷區不畫在地圖上，只存在每條灘際通道的 `phase` 裡。

### 灘際通道的進度

每條灘際通道的 `phase`（`constants.BEACH_LANE_PHASES`）只會往前走：

```mermaid
stateDiagram-v2
    blocked --> obstacleCleared: 衝鋒舟或破障車在 S_lane 待滿障礙破口時間
    obstacleCleared --> open: 破障車在雷區前緣待滿雷區破口時間
    blocked --> sealed: 破障車全滅
    obstacleCleared --> sealed: 破障車全滅
```

破口時間：破障車一次開出 `breachPassDepthM`（100 公尺）深、4 公尺寬的破口，剛好一條通道。區域每深 `breachPassDepthM` 就多開一次，時間 = 次數 × `clearSec`，至少一次。所以寬度不影響時間，深度才會。深度是車子沿登陸方向、穿過區域橫向中心時實際要開的距離（`LaneGeometry.calculateCrossingM`）：區域正對登陸方向時就是它的縱深，斜放時會長一些（縱深 ÷ cos 轉角）。障礙區與陸上雷區用同一個標準。

`sealed` 是終點。車隊留在雷區前緣承受敵火，新上岸的車改走其他通道。`open` 之後，[inlandAdvance](inlandAdvance.md) 把車隊送過雷區、開往機場。破障車怎麼標記、下水，見 [acvWave](acvWave.md#破障車)。

---

## 流程

1. `buildCells`（`MINE_CLEARING` 結束、進 `BOAT_ASSAULT` 時）：以 `obstacle.cellSizeM` 鋪滿障礙範圍，全部 `intact`，並記下穿過障礙範圍的距離（`zoneState.obstacle.depthM`）。沒有 `zoneState.lanes` 時回 `false`。
2. 破障，每條通道各自計時（`ObstacleClearing.update`，從 `BOAT_ASSAULT` 起每 tick）：這條通道已登岸的衝鋒舟，或它的破障車停在 S_lane，就開始計時。沒人在場就歸零。待滿障礙破口時間就呼叫 `clearLane`。快轉 `OBSTACLE_CLEARING` 時不用等。
3. `clearLane`：把通道內陸線（A_lane 到 E_lane）碰到的方塊設為 `cleared`，通道 `phase` 從 `blocked` 改成 `obstacleCleared`。已封死的通道維持 `sealed`。
4. 排雷，一樣每條通道各自計時：`obstacleCleared` 的通道，它的破障車停在雷區前緣（E_lane）就開始計時，沒人在場就歸零。待滿雷區破口時間（深度是 `startMineClearing` 記下的 `zoneState.landMinefieldDepthM`），通道改成 `open`。
5. `hasClearedLane`：有任何一條通道是 `obstacleCleared` 或 `open` 就回 `true`。[coordinator](coordinator.md) 用它從 `OBSTACLE_CLEARING` 進到 `ASSAULT_LANDING`。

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

## 戰前調整大小、位置與方向

台灣在控制面板的 Barriers 面板移動、縮放、旋轉各區障礙區與陸上雷區（Lua 端是 `MapOverlay`，facade 為 `LandingOps.buildMapOverlay` / `placeBarriers`）。

- 每個區域是通道座標系上的長方形：中心 `alongM`（往內陸幾公尺）、`lateralM`（往右幾公尺）、`widthM`（橫跨）、`depthM`（縱深），再順時針轉 `rotationDeg`。轉 0 度時縱深沿登陸方向。只有剛好 4 個參考點的區域可以調整。
- Lua 只送座標：地圖 overlay 的參考點，加上每區的通道座標系（原點、登陸方向）。只有台灣可以調整。區域本身由面板從 overlay 的參考點讀出來（`buildBarrierPlan`）：四條邊依長度投票決定轉角（折到 ±45 度內，讓寬度是比較橫的那一邊），所以劇本畫得不太方正時，轉角由長邊決定，不會被短邊帶歪。再在轉過的軸上取邊界得到大小與中心，並記下每個角是哪個參考點（`cornerRpNames`）；移動時每個參考點都放回自己的角。
- 操作跟飛彈陣地一樣：點一下開始，移動滑鼠看預覽，再點一下地圖確定，ESC 取消。
  - 移動：點區域本身，區域中心跟著滑鼠。不收點數。
  - 旋轉：點區域內陸邊中間的圓點，區域的縱深朝向滑鼠，每 5 度一格，最多偏離登陸方向 `maxRotationDeg`。不收點數。
  - 縮放：點區域內陸右側的方塊，那個角跟著滑鼠，對角（靠海左側）不動。
- 面板上的 −/+ 可以微調寬度、深度、轉角。
- 寬度、深度各有步距、最小公尺數與最大倍數（`stepM`、`minM`、`maxScale`，各分 `widthM` / `depthM`）。劇本原始大小比 `minM` 小時，以原始大小為下限。
- 比原始面積多的部分，每公頃收 `pointsPerHa` 點；縮小的部分用同樣價錢退點。總花費不能超過 `points`；點數不夠時，只長到付得起的大小。
- 確定障礙區的改動後（地圖上第二次點擊，或面板 −/+），同區陸上雷區自動對齊到它後面：轉角相同、中心線相同、靠海邊緣在障礙區內陸邊緣後 `frontStandoffM`（破障車等候的位置）。雷區大小不變，不收點數。預覽時雷區不動。單獨調整雷區時不會影響障礙區，兩區可以重疊；清障礙是整條通道一次清完，重疊不影響流程。
- 規則和幾何全部在面板（`barrierSizing.ts`）。按 Done 後送回每個有改動區域（包含被對齊的雷區）4 個參考點的名字和新經緯度，Lua 只把它們移過去。不屬於任何障礙區或陸上雷區的參考點會被拒絕。
- 編輯模式在劇本開始前可以重複送出，每次都以目前狀態為基準重新給點數。遊戲模式第一次送出就鎖定。

## 設定

| 路徑 | 用途 |
|---|---|
| `obstacle.cellSizeM` | 方塊邊長 |
| `breachPassDepthM` | 破障車一次破口的深度 |
| `obstacle.clearSec` | 每次障礙破口秒數 |
| `zones[].landing.obstacleArea` | 障礙範圍（藍方參考點） |
| `landMine.clearSec` | 每次雷區破口秒數 |
| `landMine.frontStandoffM` | E_lane 離雷區前緣 |
| `zones[].landing.landMinefieldArea` | 陸上雷區（藍方參考點） |
| `BARRIER_RULES`（`htmls-app/src/pages/control-panel/logic/barrierRules.ts`） | 工兵點數；寬度、深度的步距、最小公尺數、最大倍數；最大轉角；每公頃點數。`passDepthM`、`frontStandoffM` 是 Lua `breachPassDepthM`、`landMine.frontStandoffM` 的複本，`spec/modules/landingOps/barrierRules_spec.lua` 確保兩邊一致 |

---

## 相關模組

- [assaultBoat](assaultBoat.md) — 提供登岸的舟
- [acvWave](acvWave.md#破障車) — 提供破障車
- [inlandAdvance](inlandAdvance.md) — 通道 `open` 後越過雷區
- [laneGeometry](laneGeometry.md) — 方塊與碰撞
- [acvWave](acvWave.md)、[hovercraft](hovercraft.md) — 下一階段使用 cleared 通道
- [系統架構](README.md)
