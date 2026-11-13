# operationScheduler — 偵察觸發作戰排程

> 原始碼：`src/modules/strikePlanner/operationScheduler.lua`

**職責**：偵察任務成功完成後，依 `reconObjectiveId` 建立後續 air/ground operations，寫入 `reconTriggeredOperationBatches`

---

## 概述

`operationScheduler` 是偵察之後的動態作戰排程層。它不處理 UAV 發射、航線監控或衛星任務完成判定。`Recon.processQueue` 回傳這一 tick 第一次成功結算的 entry，`StrikePlanner` 的 `processRecon`（`init.lua`）再把每一筆連同 `config` 與 `plannerState` 交給本模組。本模組只接收這些已完成且成功的 `SBJ__ReconQueueEntry`，把偵察目標轉換成 `SBJ__Operation`（型別定義見 `src/core/schema.lua`）。

模組依 `reconEntry.reconObjectiveId` 查詢 `config.red.recon.strikeMappings`，逐筆決定該 mapping 要開首波還是推進既有序列。排程結果新增為一個 `SBJ__ReconTriggeredOperationBatch` 並寫入 `plannerState.dynamicOperations.reconTriggeredOperationBatches`。

後續由 [atoBuilder](atoBuilder.md) 取出 `air` operation 生成 ATO Wave，[fsemBuilder](fsemBuilder.md) 取出 `ground` operation 生成 FSEM。批次上的 `time` 與 `type` 直接沿用偵察 entry 的 `endTime` 與 `type`，下游用它們標記日誌並判斷觀測窗。

本模組不直接碰 batch 陣列的內部形狀：追加批次與四個查詢都走 [operationBatch](operationBatch.md)。air / ground 的每型別事實（模板來源表名、寫入 `operation.template` 的欄位名、模板未帶 `strikeInterval` 時的預設值）由 [operationType](operationType.md) 的 descriptor 提供，本模組保持對 operation type 泛型；新增 operation type 只需在 descriptor 表加一列。

---

## 排程生命週期

排程主流程（`OperationScheduler.schedule`）：

```mermaid
flowchart TD
    START["OperationScheduler.schedule"]
    SNAPSHOT["OperationBatch.findMostRecentSnapshot"]
    BUILD["buildOperationsForReconObjective"]
    OBJECTIVE{"reconObjectiveId 存在?"}
    MAPPING{"objective 有 mappings?"}
    REDIRECT["FrontlineRedirect.updateMappings"]
    LOOP["逐筆處理 strikeMapping"]
    INSERT{"產生了作戰?"}
    BATCH["OperationBatch.add"]
    LOG["logSchedule"]
    SKIP["累積 SKIP 結果"]

    START --> SNAPSHOT --> BUILD --> OBJECTIVE
    OBJECTIVE -->|否| SKIP
    OBJECTIVE -->|是| MAPPING
    MAPPING -->|否| SKIP
    MAPPING -->|是| REDIRECT --> LOOP --> INSERT
    SKIP --> INSERT
    INSERT -->|是| BATCH --> LOG
    INSERT -->|否| LOG
```

兩道早退分別輸出 `[SKIP] reason=recon_objective_not_assigned` 與 `[SKIP] reason=strike_mapping_not_found`。`SNAPSHOT` 在插入批次**之前**取得，反映的是這次排程所見的狀態。若 `reconState.frontlineRedirected == true`，`REDIRECT` 會改寫 mapping 名稱，使後續空中打擊改用 AAR 編組模板，詳見 [frontlineRedirect](frontlineRedirect.md)。

`LOOP` 內每一筆 mapping 的決策：

```mermaid
flowchart TD
    ENTER["strikeMapping"]
    LACM{"requiresLACM 未滿足?"}
    HOLD{"consumesSRBM 且火力暫停?"}
    TYPE{"operation type 已知?"}
    EXISTS{"OperationBatch.isScheduled?"}
    FIRST["buildFirstWaveOperation"]
    NEXTWAVE["buildNextWaveOperation"]
    NEXT["累積結果"]

    ENTER --> LACM
    LACM -->|是| NEXT
    LACM -->|否| HOLD
    HOLD -->|是| NEXT
    HOLD -->|否| TYPE
    TYPE -->|否| NEXT
    TYPE -->|是| EXISTS
    EXISTS -->|否| FIRST --> NEXT
    EXISTS -->|是| NEXTWAVE --> NEXT
```

兩道閘門分別輸出 `[SKIP] reason=lacm_not_committed` 與 `[HOLD] reason=fire_support_on_hold`。operation type 在分派前解析一次，未知型別輸出 `[ERROR] reason=unknown_operation_type`，首波與推進路徑共用這個檢查。`FIRST` 與 `NEXTWAVE` 各自都可能不產生作戰而只回報結果（原因見下方各節），但無論成功與否都回傳一筆 `SBJ__LogResult`，呼叫端不必從「沒有回傳值」反推發生了什麼。`NEXT` 之後回到 `LOOP` 取下一筆 mapping。

---

## 為什麼首波與後續波互斥

每筆 mapping 只走一條路徑：同名作戰不存在就建立首波，已存在就嘗試推進下一波。

早期實作在建立首波後仍會接著呼叫推進路徑。該路徑幾乎必然無效（首波剛建立，不可能有已執行的前導波次），但存在一個病態情形：`/1` 不存在而已執行的 `/2` 存在時，同一次偵察會同時排出 `/1` 與 `/3`。互斥化消除了這個組合。

---

## 為什麼 REUSED_CURRENT 也要去重

推進路徑先找 `/N+1` 模板。找到時以 `/N+1` 排入，狀態是 `found_next`；找不到時以 `/N` 的名稱與模板重跑一次，狀態是 `reused_current`。作戰名稱永遠是實際使用的模板名稱。

`buildNextOperation` 產生下一個作戰後，接著以 `OperationBatch.isPending` 檢查同名波次是否已排入但尚未執行，若已存在輸出 `[SKIP] reason=already_pending`。

這道檢查**必須同時涵蓋 `FOUND_NEXT` 與 `REUSED_CURRENT`**。曾經只擋 `FOUND_NEXT`，理由是「`REUSED_CURRENT` 本來就要重跑同一波」——但那讓沒有 `/N+1` 模板的 mapping 在每次偵察完成時各疊一份待執行副本。實測連續三次偵察完成會累積三份。

副本能共存的原因在下游：`fsemBuilder` 對可重試原因（目標不足、發射單位不可用）會**刻意保留 pending**，地面作戰因此可能長時間掛著，期間新的偵察完成就疊上一份，等目標出現時全部一起發射。

去重不會封死重跑：`OperationBatch.isPending` 只看未執行的作戰，所以「同一波最多一份待執行」。待執行的 `/N` 執行完，下一次偵察完成就能再排一份 `/N`。同名的已執行作戰有多份時，`findLatestExecuted` 取 batch 時間最晚的那份。

---

## 為什麼放棄的作戰是移除而不是標記

`executed` 只有一個意思：**作戰計畫真的被插進去了**（ATO wave 或 FSEM）。兩個建構器在觀察窗逾時、缺模板或插入失敗時回報不可重試的 reason，[operationBatch](operationBatch.md) 隨即把該筆作戰從 batch 移除，而不是標記成已執行。

排程器的查詢因此不需要任何額外判斷就落在正確行為上：

| 情形 | `OperationBatch.isScheduled` | `OperationBatch.findLatestExecuted` | 結果 |
|---|---|---|---|
| 首波被移除 | 判定沒排過 | 不影響 | `buildFirstWaveOperation` 重開首波 |
| 第 N 波被移除（首波仍在） | 判定排過 | 最新仍是 `/N-1` | 重新產生 `/N`，不會跳到 `/N+1` |
| 作戰仍在觀察窗內重試 | 判定排過 | 找不到已執行前導波 | `[SKIP] reason=no_executed_predecessor`，系列暫停等它打出去 |

反過來說，如果失敗的作戰被標記成已執行留在 batch 裡，`findLatestExecuted` 會把它當成合法的推進基準——第一波根本沒打成，第二波卻照排。這是這個模組最容易被忽略的失效模式，`spec/modules/strikePlanner/operationScheduler_spec.lua` 的「abandoned operations」測試群組用真的 `OperationBatch.process` 移除作戰，釘住上表三列。

---

## 波次名稱怎麼解析

波次名稱只由 `OperationBatch.parseWaveName` 解析：結尾必須是 `/<純數字>`，例如 `AIR/STRIKE/AB/W/2`。mapping 名稱、`findLatestExecuted` 的比對、下一波的編號都用它。後綴像 `1.5` 的名稱不算波次，`findLatestExecuted` 直接略過。

---

## 為什麼作戰一定要有可解析的樣板

模板表以 mapping 名稱轉出的鍵查詢（`/` 換成 `_`），是動態 key 查 map，本來就可能查無。查無時 `buildFirstWaveOperation` 輸出 `[ERROR] reason=template_not_found` 並拒絕排程。

不能放行的原因在下游：`atoBuilder` 與 `fsemBuilder` 都會無條件巡訪 `template.packages` / `template.fireSupportTasks`，缺模板的作戰若排入會讓整個 tick 中斷。這是模組的不變量——**進入批次的作戰必定帶著可用的模板**。

---

## 為什麼 LACM 閘門放在 mapping 迴圈層級

帶 `requiresLACM = true` 的 mapping 只有在 `plannerState.lacm.enabled == true` 時才處理，否則輸出 `[SKIP] reason=lacm_not_committed`。

閘門刻意放在 mapping 迴圈，**不放在建構函式內**。放在建構函式只擋得到首波：一旦首波已存在，流程走的是推進路徑，閘門完全不會被諮詢，後續波就繞過了限制。

`plannerState.lacm.enabled` 是 sticky 旗標——CSG 就位時設 true 後不再清除，語義是「LACM 兵力已投入」而非「齊射待發」。齊射與否由 `hasLaunched` 記錄（見 `src/modules/strikePlanner/init.lua` 的 `launchLACMSalvo`），因此齊射後閘門仍然放行。

帶 `consumesSRBM = true` 的 mapping 在 `plannerState.fireSupportOnHold == true` 時暫停（`[HOLD] reason=fire_support_on_hold`），避免 SRBM 彈藥在艦隊抵達前耗盡。這和 `requiresLACM` 是同一種模型：由 mapping 宣告它依賴的資源，不靠名稱比對。

---

## 日誌輸出

producer（`buildMappingOperation` 與它分派的 `buildFirstWaveOperation`、`buildNextWaveOperation`）直接回傳 `SBJ__LogResult`，每列由 `mappingResult` 帶上 mapping 的 `operation` 與 `type`，`logSchedule` 只負責建立 `LogFormat.report`、`addAll` 後 `emit()`，中間沒有轉換層。詳見 [logFormat](../logFormat.md)。

批次層級的排程快照（`endTime`、`scheduled`、`airOps` 等）以 `LogFormat.fields()` 接在 report 的 action 之後，因此不進入 entry rollup —— `total` 恆等於本次處理的 mapping 數。該快照在插入新批次**之前**取得，反映的是這次排程所見的狀態。

```text
[DYNAMIC_OPERATIONS] dynamicOperationScheduling: Schedule dynamic operations endTime=... scheduled=1 airOps=0 groundOps=0 mostRecentTime=none nextOperationBatchTime=none | total=2 ok=1 skip=1
  [OK]   operation=AIR/STRIKE/AB/W/1 type=air action=schedule_new
  [SKIP] operation=GND/STRIKE/C2/N/2 type=ground reason=already_pending
```

沒有任何 mapping 產生結果時，report 補上一筆 `[SKIP] reason=no_operations_to_schedule`，避免整批靜默。`buildNextOperation` 回傳的 status（`found_next`、`reused_current`）直接就是 log token。

---

## Public API

模組表上只剩 `schedule`，唯一的呼叫端是 `init.lua` 的 `processRecon`。`buildNextOperation` 已改為私有函式（`local function`），測試改經 `schedule` 這個真實入口驗證推導結果，不再直接呼叫或 stub 它；其狀態契約見上方「為什麼推導不出下一波時不排程」。batch 查詢（`isScheduled`、`isPending`、`findLatestExecuted`、`findMostRecentSnapshot`）住在 [operationBatch](operationBatch.md)。

| 函數 | 參數 | 回傳 | 說明 |
|---|---|---|---|
| `schedule(config, plannerState, reconEntry)` | `SBJ__Config`, `SBJ__StrikePlannerState`, `SBJ__ReconQueueEntry` | 無 | 依完成偵察 entry 建立後續作戰，必要時新增批次並輸出 log |

`plannerState` 讀取的欄位：

| 欄位 | 用途 |
|---|---|
| `recon` | 讀取 `frontlineRedirected` sticky 旗標並套用 mapping rewrite |
| `dynamicOperations.reconTriggeredOperationBatches` | 交給 operationBatch 查詢既有/待執行作戰，並在有新作戰時追加批次 |
| `lacm` | 讀取 sticky 的 `enabled`，判斷帶 `requiresLACM` 的 mapping 是否可排程 |
| `fireSupportOnHold` | 暫停帶 `consumesSRBM` 的 mapping |

---

## config / constants / saveData 參考

| 類型 | 路徑 | 用途 |
|---|---|---|
| `config` | `config.red.recon.strikeMappings` | 依 `reconObjectiveId` 取得後續 strike mappings；mapping 可帶 `requiresLACM`、`consumesSRBM` 宣告資源前提 |
| `config` | `config.red.recon.frontlineRedirect` | 交由 `FrontlineRedirect.updateMappings` 判斷是否改寫 mapping 名稱 |
| `config` | `config.red.packageTemplates` | `air` operation 的模板來源，鍵為 mapping 名稱的 `/` 換 `_` |
| `config` | `config.red.fireSupportTaskTemplates` | `ground` operation 的模板來源，鍵同上 |
| `config` | `config.red.air.strikeInterval` | `air` 作戰的預設 `strikeInterval`；`ground` 固定為 `0` |
| `saveData` | `saveData.red.dynamicOperations.reconTriggeredOperationBatches` | 寫入偵察觸發作戰批次；同時作為既有/待執行作戰查詢來源 |
| `saveData` | `saveData.red.recon.frontlineRedirected` | 由 `FrontlineRedirect.updateMappings` 讀取；本模組不直接改寫 |
| `saveData` | `saveData.red.surface.lacm` | 以 `plannerState.lacm` 讀取 sticky 的 `enabled` |
| `saveData` | `saveData.red.amphibOps.fireSupportOnHold` | 以 `plannerState.fireSupportOnHold` 讀取 |
| `constants` | `constants.TAGS.DYNAMIC_OPERATIONS` | 輸出排程 report |

---

## 相關模組

- [recon](recon.md) — 回傳偵察完成的 entry，由 `init.lua` 交給 scheduler
- [frontlineRedirect](frontlineRedirect.md) — 提供 sticky redirect 後的 mapping 改寫
- [operationBatch](operationBatch.md) — 追加批次與 batch 查詢
- [operationType](operationType.md) — air / ground 的模板來源、欄位名與預設間隔
- [atoBuilder](atoBuilder.md) — 消費 `air` operation，生成 ATO Wave
- [fsemBuilder](fsemBuilder.md) — 消費 `ground` operation，生成 FSEM
- [系統架構](README.md)
