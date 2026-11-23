# directFirePrep — 直接火力準備

> 原始碼：`src/modules/landingOps/directFirePrep.lua`

**職責**：突擊上陸階段對登陸區的直接火力準備。兩條路：

- **艦砲**：052D 所屬的水面行動群（SAG）對空/機降區內的可移動設施開火
- **戰機**：排一架偵察機看登陸區，找到的目標由 [strikePlanner](../strikePlanner/README.md) 派機打擊

---

## 艦砲：attackAirlandingZone

[coordinator](coordinator.md) 每個 tick（`landingCheck.lua`，每 5 分鐘）對每個作戰區呼叫 `attackAirlandingZone(amphibOps, zone, zoneState, contacts)`，`contacts` 是這個 tick 已取得的紅方接觸。沒有獨立的 CMO 事件。

只在 `BOAT_ASSAULT`、`OBSTACLE_CLEARING`、`ASSAULT_LANDING` 開火。SAG 要等 `MINE_CLEARING` 結束、`moveToLaunchStations` 送出後才開往開火站，之前的階段沒有船在射程內。

每個 `zone.sags` 各自判斷，任一步不成立就跳過這個 SAG：

1. 在 SAG `area` 內、`typed` 為 `FACILITY_MOBILE` 的接觸當目標
2. SAG 編組裡的 `TYPE_052D`，離 `to.amphibiousVehicleStagingArea` 最後一點小於 `fireSupport.sagStationNm` 才算到位（`GameUtils.isWithinNm`）
3. 有目標也有到位的 052D，就把編組對地武器管制設為 `TIGHT`，再用 `AttackManager.attackContacts` 讓到位的 052D 以 `HPJ_38` 射擊

每個目標的射擊彈數是 `fireSupport.airlandingShotQty` 除以目標數（無條件捨去），也就是一個 SAG 每次全部目標合計的彈數。目標數多於彈數時，每個目標分到 0 發。每個 tick 都會再打一輪，直到區內沒有目標或階段結束。

## 戰機：scheduleAirRecon

[coordinator](coordinator.md) 在作戰區進入 `WAITING_ASSAULT` 時呼叫 `scheduleAirRecon(config, reconState, zone)`。`zone.air.reconTemplate` 有值時，經 `StrikePlanner.addReconEntry` 排入偵察；之後依偵察目標的 `strikeMappings`（例如 `LANDING_SUPPORT_NORTH`）派機打擊，這段由 strikePlanner 負責。

---

## 公開 API

| 函式 | 說明 |
|---|---|
| `attackAirlandingZone(amphibOps, zone, zoneState, contacts)` | 回傳這個 tick 開火的 SAG 數；階段不對、無目標或 052D 未到位的 SAG 不開火 |
| `scheduleAirRecon(config, reconState, zone)` | 該區有 `reconTemplate` 就排入偵察 |

---

## 設定

| 設定 | 說明 |
|---|---|
| `config.red.amphibOps.fireSupport.airlandingShotQty` | 一個 SAG 每次全部目標合計的射擊彈數 |
| `config.red.amphibOps.fireSupport.sagStationNm` | 052D 離開火站多近才開火（海浬） |
| `zone.sags[]` | SAG 描述：`groupName`、`area`（目標區）、`to.amphibiousVehicleStagingArea`（最後一點是開火站） |
| `zone.air.reconTemplate` | `config.red.recon.templates` 的鍵 |
