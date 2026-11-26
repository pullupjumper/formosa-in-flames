# fireSupport — 火力支援

> 原始碼：`src/modules/landingOps/fireSupport.lua`

**職責**：登陸作戰的火力支援。三件事：

- **SRBM 暫停閘門**：SRBM 彈量過低且艦隊尚未全部到位時，暫停對地火力支援
- **艦砲**：052D 所屬的水面行動群（SAG）對空/機降區內的可移動設施開火
- **戰機**：排一架偵察機看登陸區，找到的目標由 [strikePlanner](../strikePlanner/README.md) 派機打擊

---

## SRBM 暫停閘門：evaluateGate

`FireSupport.evaluateGate` 由 [coordinator](coordinator.md) 在 `process` 末尾執行，防止 SRBM 在艦隊抵達之前耗盡彈藥。旗標存於 `amphibOps.fireSupportOnHold`，由 [strikePlanner/operationScheduler](../strikePlanner/operationScheduler.md) 在排程偵察驅動打擊時讀取，用來暫停帶 `consumesSRBM` 的 mapping。

```mermaid
flowchart TD
    START["evaluateGate"]
    ARRIVED{"所有 zone 已到位"}
    RESUME["解除暫停"]
    SKIP["不動作"]
    LOW{"SRBM 總量 < 門檻"}
    HOLD["啟動暫停"]

    START --> ARRIVED
    ARRIVED -->|是且已暫停| RESUME
    ARRIVED -->|否| LOW
    ARRIVED -->|是且未暫停| SKIP
    LOW -->|是| HOLD
    LOW -->|否| SKIP
```

圖上省略兩個提早 return：已暫停且未到位時直接略過；`landingState.ground` 缺失或查不到庫存報告時靜默略過（測試存檔或部分初始化的情境）。

### 為什麼釋放後不會再暫停？

phase 機只往前走，「所有 zone 到位」一旦成立就永遠成立，所以閘門是單調的：HOLD → RESUME 之後不會再 toggle。已暫停或已到位時不再查庫存，省一次 `getAmmoInventory`。

「到位」指 phase 在 `WAITING_ASSAULT` 或之後（`Phase.isAtOrAfter`）。

## 直接火力準備：directFirePrep

[coordinator](coordinator.md) 每個 tick（`landingCheck.lua`，每 5 分鐘）對每個作戰區呼叫 `directFirePrep(amphibOps, zone, zoneState, contacts)`，`contacts` 是這個 tick 已取得的紅方接觸。沒有獨立的 CMO 事件。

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
| `evaluateGate(config, landingState, getAmmoInventory)` | 更新 `amphibOps.fireSupportOnHold`。切換時回傳 `{ tag, fields }`（`HOLD` 或 `RESUME`）供呼叫端寫 log，否則回傳 `nil`。`getAmmoInventory` 由呼叫端傳入（實際為 `MissileSystem.getAmmoInventory`），閘門自己帶 `SRBM` 與紅方。log 的 `scope` 欄位仍是 `fireSupportGate` |
| `directFirePrep(amphibOps, zone, zoneState, contacts)` | 無回傳值；階段不對、無目標或 052D 未到位的 SAG 不開火 |
| `scheduleAirRecon(config, reconState, zone)` | 該區有 `reconTemplate` 就排入偵察 |

---

## 設定

| 設定 | 說明 |
|---|---|
| `config.red.amphibOps.fireSupport.srbmHoldAmmoPct` | SRBM 總彈量百分比下限 |
| `config.red.amphibOps.zones[]` | 判斷「所有 zone 已到位」的範圍 |
| `config.red.amphibOps.fireSupport.airlandingShotQty` | 一個 SAG 每次全部目標合計的射擊彈數 |
| `config.red.amphibOps.fireSupport.sagStationNm` | 052D 離開火站多近才開火（海浬） |
| `zone.sags[]` | SAG 描述：`groupName`、`area`（目標區）、`to.amphibiousVehicleStagingArea`（最後一點是開火站） |
| `zone.air.reconTemplate` | `config.red.recon.templates` 的鍵 |

---

## 相關模組

- [coordinator](coordinator.md) — 呼叫端
- [missileSystem/init](../missileSystem/init.md) — `getAmmoInventory` 提供庫存報告
- [strikePlanner/recon](../strikePlanner/recon.md) — 反向讀取 `fireSupportOnHold`
