# rules.lua

飛彈連「下一步要做什麼」的唯一判斷處。

> Source: `src/modules/missileSystem/rules.lua`

責任摘要：把觀察到的情況（state、彈量、會合、經過秒數、policy 開關）轉成一串有順序的步驟名稱。會合的條件也在這裡。不呼叫 CMO、不寫 state；要讀 CMO 的觀察以函式傳進來，只在需要的分支呼叫。

---

## 概觀

missileSystem 的流程分成三層：

| 層 | 檔案 | 做什麼 |
|---|---|---|
| 判斷 | `rules.lua` | 看觀察表，回傳步驟清單 |
| 執行 | [arrival](arrival.md)、[cycle](cycle.md)、[init](init.md) | 收集觀察表 → 問 Rules → 照步驟呼叫 handler，產生 log |
| 寫入 | [transitions](transitions.md) | 唯一寫 state、裝填計時、收車計時的地方 |

步驟名稱放在 `Rules.STEP`。每個執行端有自己的 handler 表，handler 一律是 `fun(ctx, observation): SBJ__LogResult|nil`，由 `Shared.executeSteps` 依序執行。

觀察只有兩種：完整，或 `nil`（例如 `SBJ__ReloadPair` 缺任何一端就是 nil）。Rules 先檢查 nil 才發出會讀觀察的步驟，所以 handler 拿到的觀察不會缺欄位，也不需要轉型。

成本政策只有一種：查 state 與單位是即時的，讀彈量、讀區域這類 CMO 查詢是函式，Rules 走到那個分支才呼叫。

---

## 主要機制

### 抵達陣地（`evaluate*Arrival`）

每個陣地一個函式：`evaluateFiringPointArrival`、`evaluateHideAreaArrival`、`evaluateReloadPointArrival`、`evaluateAmmunitionTransferPointArrival`。

會合條件（module-local）：

- `hasMetTransloader(pair, isAuto)`：觸發端狀態可會合（自動模式要 REPOSITIONING / RELOAD）→ 發射車低彈 → 補給車有彈 → 兩車在同一 RL 區。
- `hasMetCanisterStock(transloaderState, isAuto, isInSameAmmunitionTransferPoint)`：狀態可會合 → 補給車彈量 0 → 和彈箱庫存在同一 ATP 區。

補給可能性（module-local，只在自動模式用）：

- `canResupply(pair, hasTransloaderState)`：補給車還在遊戲裡，且自己有彈，或它的彈箱庫存還在遊戲裡且有彈（`pair.hasCanisterStockAmmo()`）。補給車有 state 但配對是 nil，代表補給車已被摧毀，回 false。補給車沒有 state 屬設定問題，回 true，讓原本的 WARN 繼續出現。
- 不存任何新 state：每次定時檢查與每次抵達都用當下的事實重算。補給不可能時，發射車與補給車都離開循環，不會無限等待。
- `returnToStationStep(tickCtx)`：發射車離開 RL 的去處。SAM（`shouldStayDeployed`）回 FP，其他回 HA。裝填完成與放棄補給共用。

| 陣地 | 條件 | 步驟 |
|---|---|---|
| FP | 自動模式路過：`isPassingPosition`（目的地不是 FP，或不在自己作戰區的 FP） | 無 |
| FP | `countsAsFiringPointArrival`（手動模式下只要是發射車就算） | `ARRIVE_AT_FIRING_POINT` |
| HA | 是發射車 + `hideOnEnterHA` + 自動模式路過：`isPassingPosition`（目的地不是 HA，或不在自己作戰區的 HA） | 無 |
| HA | 是發射車 + `hideOnEnterHA` + 彈量足 | `HIDE_LAUNCHER` |
| HA | 是發射車 + `hideOnEnterHA` + 低彈 + 自動模式 + `canResupply` | `SET_STATIC`（收車倒數結束後由定時循環送去 RL） |
| HA | 是發射車 + `hideOnEnterHA` + 低彈 + 自動模式 + 補給不可能 | `HIDE_LAUNCHER` |
| RL | 自動模式路過：不在自己作戰區的 RL，或抵達的是彈量足的發射車 | 無 |
| RL | 配對不完整 | `SET_STATIC` |
| RL | 有會合 | `START_RELOAD` |
| RL | 沒會合 | `SET_STATIC`，若 `hideTransloaderOnRLNoMeeting` + 抵達的是補給車 + 配對發射車彈量足，再加 `HIDE_UNMET_TRANSLOADER` |
| ATP | 有會合 | `START_TRANSLOAD` |
| ATP | 自動模式路過：抵達的是發射車、補給車還有彈，或不在自己作戰區的 ATP | 無 |
| ATP | 沒會合，其他情況 | `SET_STATIC` |

自動模式下，車只停在彈量指定的目的地：低彈發射車停自己的 RL，補給車停自己的 RL，空的補給車停自己的 ATP。其他 RL / ATP 一律算路過。FP 與 HA 無法用彈量判斷去處（彈量足的發射車可能去 FP 也可能回 HA），所以改看 `launcherState.destination`：`Transitions.startMove` 下令成功時記下指令的陣地類型，發射車只停在「被派去的類型」且「自己作戰區」的 FP / HA（`Meeting.isInOwnPosition`）。沒有 `destination` 的舊存檔照舊停在自己作戰區的任何 FP / HA。觸發器只篩陣營，任何一連的車都會觸發，所以「自己作戰區」要用車的位置判斷（`Meeting.findReloadArea`、`Meeting.findAmmunitionTransferPointArea`）。手動模式不分路過。

### 發射車定時循環（`evaluateLauncherTick`）

- **STATIC（只在自動模式）**：倒數未滿 `stowTime` → 不動（不讀彈量）。低彈且已在自己的 RL（等補給車）→ 補給車有彈且在同一 RL 區就 `START_RELOAD`；補給不可能就立刻 `returnToStationStep` + `COMPLETE_STOW`；否則以收車倒數當重試間隔，倒數結束只在補給車閒置（HIDE，或 STATIC 且有彈）時再叫它來 RL，發射車不動，最後 `COMPLETE_STOW`。其餘以「需要裝填」＝低彈且 `canResupply` 判斷：沒有收車倒數且不需要裝填 → 不動；沒有倒數但需要裝填 → `START_STOW`；倒數結束 → 不需要裝填就 `returnToStationStep`，需要裝填就去 RL，補給車閒置時一起叫來（補給車在路上或在轉運就不打斷；補給車沒有 state 時改成 WARN 步驟，發射車照樣出發），最後 `COMPLETE_STOW`。
- **RELOAD（兩種模式）**：自動模式下補給不可能（補給車被摧毀）→ `CANCEL_RELOAD`（不裝彈，回 STATIC）+ `returnToStationStep`。其餘先 `ENSURE_RELOAD_CLOCK`。`reloadTime` 已過 + 有會合（含仍低彈）→ `COMPLETE_RELOAD`；自動模式下，補給車存量多於這次裝填量（`pair.buildReload().count`）就加 `HIDE_TRANSLOADER_AFTER_RELOAD`，再 `returnToStationStep`。
- STATIC 和 RELOAD 互斥（出發只會變成 REPOSITIONING），所以一次判斷就夠。
- 裝填是先算後裝（`Ammo.buildReload`），所以裝填後的存量在判斷時就知道。「補給車在 RL 區」由會合保證：同一連的發射車與補給車共用一個作戰區（`deployment_spec` 對 config 釘住這件事）。

### 補給車定時循環（`evaluateTransloaderTick`）

- **STATIC**：自動模式 + 彈量 0 → 彈箱庫存不在遊戲裡或沒彈時，在某個 RL 區就 `HIDE_EMPTY_TRANSLOADER`（不再去 ATP，避免 RL 與 ATP 之間空跑），不在 RL 區就 `RECALL_TO_RELOAD_POINT` 先開回 RL，到了再掩蔽；和彈箱庫存在同一 ATP 區就 `START_TRANSLOAD`（彈箱庫存晚到也能開始），在某個 RL 區就 `MOVE_TO_AMMUNITION_TRANSFER_POINT`。
- **RELOAD**：自動模式下彈箱庫存不在遊戲裡或沒彈 → `CANCEL_RELOAD` + `RECALL_TO_RELOAD_POINT`：空車開回 RL，抵達後由 STATIC 分支掩蔽，不在 ATP 就地消失。其餘先 `ENSURE_RELOAD_CLOCK`。`reloadTime` 已過 + 彈量 0 + 有會合 → 彈箱庫存沒有狀態就 `FAIL_CANISTER_STOCK_STATE_NOT_FOUND`，否則 `COMPLETE_TRANSLOAD`，自動模式再 `RECALL_TO_RELOAD_POINT`。

### Facade 用的判斷

| 函式 | 呼叫端 | 說明 |
|---|---|---|
| `canSendToFiringPoint(launcherState, isLowAmmo)` | `sendToFiringPoint` | HIDE 且彈量足 → true（直接卸出隱蔽區並前往 FP，不走 step） |
| `evaluateReadiness(launcherState, isLowAmmo)` | `evaluateReadiness` | 不是 HIDE → `NOT_HIDDEN`；低彈 → `LOW_AMMO`；否則 `READY` |
| `isInPosition(launcherState)` | `sendToFiringPoint` | `STATIC` 算在位置上 |
| `isDeployed(launcherState)` | `abortFireTask` | STATIC / REPOSITIONING 才算已出門 |
| `shouldStayDeployed(missileSystemType)` | `completeFireTask`、`abortFireTask`、cycle | SAM 守領空，任務結束留在原地，低彈量才撤收去 RL，裝填後回 FP；唯一的 SAM 判斷 |
| `countsAsFiringPointArrival(launcherState, isAuto)` | 抵達 FP | 手動模式沒有 REPOSITIONING，一律算在移動中 |

前兩個的 `isLowAmmo` 是 callback，只在單位 HIDE 時才呼叫：FSP 每輪都會問，移動中的單位不必讀彈量。

---


## 測試

`spec/modules/missileSystem/rules_spec.lua` 是表格測試：一行 = 觀察 → 步驟清單，不需要 stub。觀察函式用 `answer(value)` 產生；`value` 為 nil 時一被呼叫就讓測試失敗，用來釘住「這個分支不該讀 CMO」。新增或修改判斷時先在這裡加一行。

---

## 相關模組

- [transitions](transitions.md)
- [meeting](meeting.md)
- [arrival](arrival.md)
- [cycle](cycle.md)
- [init](init.md)
