# Missile System 模組架構

本文件說明 `src/modules/missileSystem/` 的整體功能與在遊戲中的可見流程。各子模組實作細節請參閱對應文件。

---

## 模組定位

`missileSystem` 負責飛彈系統的再裝填、運補與掩蔽流程控制，核心目標有三個：

- 讓機動發射車與防空飛彈車具備持續火力支援能力（不是打一波就失能）
- 讓機動車組在補給與掩蔽間切換，提升生存性
- 把「補給鏈是否完整」轉化為遊戲內可見的戰力起伏

支援類別：`mlrs`、`srbm`、`mrbm`、`glcm`、`ascm`、`sam`。

---

## 在遊戲中可見的流程

**彈藥循環流程**

當機動發射車彈量低於門檻或剛在 FSP 射擊完時，模組會啟動補給流程：

- 進入 `stowTime` 等待視窗，模擬射擊／撤收時間，期間不立即機動
- stow 結束後若仍低於 `ammoThreshold`，機動發射車前往 RL（Reload Point，再裝填陣地）；若彈量已充足（FSP 收車情境），則直接回 HA
- 彈藥補給車從 MASK 建築拉出後與機動發射車在 RL 交會，進入再裝填計時
- 彈藥補給車彈量耗盡時，再前往 ATP（Ammunition Transfer Point，彈藥轉運點）與彈箱庫存交會
- 轉運完成後彈藥補給車回 RL 待命
- 補給不可能時（補給車被摧毀，或補給車沒彈且彈箱庫存被摧毀或沒彈），發射車放棄裝填或等待，TEL 回 HA、SAM 回 FP；空的補給車不再去 ATP，先開回 RL 再進建築掩蔽。每次檢查都由當下事實判斷，不另存 state

**再裝填後的機動與存活流程**

- 非 SAM（TEL 類）：補完後回 HA（Hide Area，掩蔽陣地），可進一步進入 MASK 建築掩蔽
- SAM（防空飛彈車）：補完後優先回 FP（Firing Point，射擊陣地）恢復防空火網覆蓋

**區域觸發的即時更新機制**

當機動車組進入 FP/HA/RL/ATP 各陣地區域時，模組會立即更新狀態與武器管制。

**HA 與 RL 的掩蔽判定差異**

- 主要掩蔽觸發點是 `HA`：若 `hideOnEnterHA=true` **且機動發射車彈藥充足**，抵達 HA 才會執行 `Concealment.hideUnit(...)`；若已低於 `ammoThreshold` 則不自動掩蔽，改成 `STATIC`，收車倒數後前往 RL 補給；補給已不可能時照樣掩蔽
- `RL` 不會直接讓機動發射車進建築掩蔽
- 只有在 RL 未交會且 `hideTransloaderOnRLNoMeeting=true` 時，才可能讓彈藥補給車回到掩蔽狀態

---

## 電腦控制與玩家控制陣營的流程差異

| 面向 | 電腦控制陣營（`isAuto=true`） | 玩家控制陣營（`isAuto=false`） |
|---|---|---|
| 低彈量後自動啟動運補 | 會 | 不會（依玩家/外部流程） |
| 抵達 HA 後自動掩蔽 | 彈藥充足才會（載入 MASK 建築）；低彈量則改成 STATIC 以便繼續前往 RL 補給，補給已不可能時照樣掩蔽 | 預設不自動 |
| RL 未交會時彈藥補給車處理 | 依機制決定是否掩蔽 | 預設不掩蔽 |
| 再裝填流程完成後動作 | 自動回 FP/HA | 主要由手動決策延續 |

重點：電腦控制陣營採自動化流程，玩家控制陣營採手動流程。

---

## 補給流程總覽（電腦控制 / 玩家控制）

**電腦控制陣營（`isAuto=true`）**

```mermaid
flowchart TB
    CN_TICK[scheduledReloadHideCheck定時檢查] --> CN_LOW{低彈量?}
    CN_LOW -->|Yes| CN_MOVE[自動調度機動發射車與彈藥補給車前往 RL]
    CN_LOW -->|No| CN_KEEP[維持當前部署]

    CN_MOVE --> CN_RL{RL 交會成功?}
    CN_RL -->|Yes| CN_RELOAD[開始 reload 計時並完成再裝填]
    CN_RL -->|No| CN_FAIL[回 STATIC；僅彈藥補給車可依設定回掩蔽]

    CN_RELOAD --> CN_BRANCH{飛彈系統類型}
    CN_BRANCH -->|SAM| CN_FP[自動回 FP]
    CN_BRANCH -->|TEL 類| CN_HA[自動回 HA]
    CN_HA --> CN_MASK[進入 MASK 建築掩蔽]

    CN_RELOAD --> CN_RU0{彈藥補給車彈量=0?}
    CN_RU0 -->|Yes| CN_ATP[自動前往 ATP]
    CN_RU0 -->|No| CN_RLREADY[彈藥補給車回 RL 待命]
    CN_ATP --> CN_ATPMEET{ATP 交會成功?}
    CN_ATPMEET -->|Yes| CN_TRANSFER[彈箱庫存轉運完成]
    CN_TRANSFER --> CN_RLREADY
```

**玩家控制陣營（`isAuto=false`）**

```mermaid
flowchart TB
    TW_CTRL[玩家或外部流程下達移動] --> TW_RL[機動車組進入 RL/ATP 陣地]
    TW_RL --> TW_MEET{交會成功?}
    TW_MEET -->|Yes| TW_RELOAD[開始 reload 計時並完成再裝填]
    TW_MEET -->|No| TW_WAIT[維持待命 / 重新部署]
    TW_RELOAD --> TW_NEXT[後續移動與掩蔽由玩家決定]
```

---

## 電腦控制陣營補給流程

電腦控制陣營的補給流程不只依賴`UnitEntersArea`事件觸發更新狀態，而是由定時檢查主動驅動：

- `scheduledReloadHideCheck.lua` 週期呼叫 `processSide(config, saveData, constants.SIDES.RED)`；auto / manual 由 `config.red.ground.policy.isAuto` 決定
- 機動發射車低彈量或剛完成 FSP 射擊時，先進入 `stowTime` 等待視窗（由 `launcherState.stowStartTime` 記錄起點），倒數結束才實際機動，避免射擊後立即撤收
- stow 結束時若彈量已充足（典型 FSP 收車情境），直接回 HA；若仍低彈量，則自動觸發「機動發射車 + 彈藥補給車」同步前往 RL
- 彈藥補給車彈量歸零時，會自動觸發彈藥補給車前往 ATP 補給
- 機動發射車裝填完畢後，防空飛彈車自動回 FP；TEL 類自動回 HA
- 電腦控制陣營 `moveToPosition` 呼叫 `processArrival`，依 `config.red.ground.policy` 開啟 `hideOnEnterHA=true`，抵達 HA 陣地且彈藥充足時自動執行建築掩蔽（低彈量單位不掩蔽，避免阻斷後續前往 RL 的補給流程；補給已不可能時照樣掩蔽）
- 電腦控制陣營亦可在 RL 未交會時，依 `hideTransloaderOnRLNoMeeting=true` 讓彈藥補給車回到掩蔽狀態（不是機動發射車）

---

## 戰術效果（設計意圖對應）

| 設計機制 | 遊戲中的效果 |
|---|---|
| RL 交會 + 再裝填時間 | 形成射擊節奏與火力間隙，避免連續無限火力投射 |
| ATP 二級補給 | 補給流程可被中斷，摧毀彈箱庫存可成為有效戰術 |
| TEL 回 HA + 建築掩蔽 | 降低被持續偵蒐與反制打擊的機率 |
| SAM 補完回 FP | 防空火網覆蓋恢復較快，空域威脅起伏更明顯 |
| 狀態機（STATIC/REPOSITIONING/RELOAD/HIDE） | 流程可預期、可調校、可在 UI/事件中解讀 |

---

## 關鍵失效情境（劇本中可觀察）

**情境 A：彈藥補給車被摧毀**

- 對應資料欄位 `transloaders[*].weaponCountCurrent` 會下降或歸零
- 機動發射車短期仍可作戰，但無法進行再裝填

**情境 B：彈箱庫存被摧毀**

- 對應 `canisterStocks[*].weaponCountCurrent` 歸零
- 彈藥補給車用盡後無法再裝填，該作戰區飛彈系統續戰力將衰退

**情境 C：未在同一陣地交會**

- 機動發射車與彈藥補給車若未在同一 RL 陣地交會，無法進入有效 `RELOAD` 完成狀態
- 彈藥補給車若未在同一 ATP 陣地與彈箱庫存交會，將無法完成再裝填

---

## 參數用途對照（`config`）

| 參數路徑 | 說明 |
|---|---|
| `config.*.ground.missileSystemTypes.<type>.ammoThreshold` | 再裝填啟動門檻 |
| `config.*.ground.missileSystemTypes.<type>.reloadTime` | 再裝填所需時間 |
| `config.*.ground.missileSystemTypes.<type>.stowTime` | 射擊／低彈量觸發後的 stow 等待時間 |
| `config.*.ground.missileSystemTypes.<type>.transloaders[*].unitCount` | 彈藥補給車數量 |
| `config.*.ground.missileSystemTypes.<type>.canisterStocks[*].weaponCountDefault` | 彈箱庫存的初始彈量 |
| `operationalArea` 的 FP/HA/RL/ATP 陣地位置 | 補給路徑與交會條件 |

---

## 模組依據與執行結果

**主要依據**

- `saveData.*.ground.*` 當前狀態：每個單位只存名字、`state`、`operationalArea`、reload / stow 開始時間、目前彈數
- `config.*.ground.*` 的機動車組與區域配置：武器、彈藥門檻、彈量上限、車數、配對連結、訊息都在這裡，執行期以系統類型加單位名字查，改 config 後讀舊存檔也吃新值
- 想定事件：`UnitEntersArea`、定時腳本觸發

**主要結果**

- 機動車組移動與射擊管制命令（移動、武器管制）
- 彈藥庫存變化（機動發射車/彈藥補給車/彈箱庫存）
- 利用 CMO `cargo` 裝載/卸載機制，模擬機動車組進入現成建築(warehouse)進行隱藏（`cargoProxy` 負責把地面單位轉成建築上的 cargo proxy）
- 事件trigger 與 zone 移除與創建結果（由玩家手動部署單位部署陣地）

---

## 與其他模組的整合（流程面）

| 整合點 | 實際作用 |
|---|---|
| `scheduledReloadHideCheck.lua` | 提供定時檢查，驅動再裝填、機動流程 |
| `moveToPosition.lua` | 機動車組進入陣地後，立即更新對應狀態與武器管制 |
| `strikePlanner/fireSupportPlan.lua` | FSP 射擊後呼叫 `MissileSystem.completeFireTask`，觸發 stow 等待視窗 |
| `addMissileSystems.lua`（special action） | 經 `MissileSystem.deploySide` 創建飛彈系統單位與 context，常用於測試/重部署 |
| `destroyUnits.lua` / `taiwaneseAssetIsDestroy.lua` | 彈藥車與彈箱庫存戰損同步反映到庫存與後續火力支援能力 |
| `unitStatusUI.lua` | 將狀態與作戰區域可視化，利於除錯與調校 |

---

## 模組文件索引

- [init](init.md)
- [arrival](arrival.md)
- [cycle](cycle.md)
- [rules](rules.md)
- [transitions](transitions.md)
- [movement](movement.md)
- [meeting](meeting.md)
- [ammo](ammo.md)
- [concealment](concealment.md)
- [cargoProxy](cargoProxy.md)
- [deployment](deployment.md)
- [groundStateStore](groundStateStore.md)
- [positionZones](positionZones.md)
- [triggers](triggers.md)
- [shared](shared.md)
