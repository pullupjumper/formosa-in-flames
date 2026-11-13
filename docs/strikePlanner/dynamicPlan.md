# dynamicPlan — 動態計畫插入 pipeline

> 原始碼：`src/modules/strikePlanner/dynamicPlan.lua`

**職責**：air 與 ground 共用的「評估目標 → 拷貝模板 → 建構器填入 → 命名 → 寫入計畫 → 登記名稱」路徑。型別差異由 [operationType](operationType.md) 的 descriptor 提供，本模組不分支在 `"air"` / `"ground"` 字串上。

---

## 概述

[atoBuilder](atoBuilder.md) 與 [fsemBuilder](fsemBuilder.md) 中間那段真正不同的工作（機隊驗證、發射單元驗證）留在各自模組；前後兩段一樣的工作收進這裡。建構器把自己包成一個 `SBJ__DynamicBuilder` 交給 `DynamicPlan.process`，由本模組驅動 [operationBatch](operationBatch.md) 跑一個 tick：

```mermaid
flowchart LR
    BATCH["OperationBatch.process<br>每個到期 operation 呼叫 tryInsert"]
    EVAL["evaluateTargets<br>逐 package / task 評估"]
    GATE{"qualifiedCount > 0?"}
    SKIP["SKIP<br>builder.noTargetsReason"]
    COPY["Utils.deepCopy(template)"]
    BUILD["builder.build(copy, targetsByIndex)<br>建構器自己的驗證與組裝"]
    INSERT["addPlan<br>命名 → 寫入 → 登記"]

    BATCH --> EVAL --> GATE
    GATE -->|否| SKIP
    GATE -->|是| COPY --> BUILD --> INSERT
```

`build` 回傳 `nil` 與失敗結果時，該結果原樣交回 operationBatch，不寫入任何計畫。

---

## `process`

`DynamicPlan.process(config, plannerState, contacts, builder)` 呼叫 `OperationBatch.process(reconTriggeredOperationBatches, builder.operationType, params)`，`params` 由 builder 與 config 組成：

| `params` 欄位 | 來源 |
|---|---|
| `currentTime` | `builder.currentTime` |
| `windowSec` | `config.red.recon.observationWindowSec` |
| `retryableReasonSet` | `builder.retryableReasonSet` |
| `tryInsert(batchedOp)` | 本模組的私有 `tryInsert` |

`tryInsert` 對每個到期 operation 依序做：

1. `evaluateTargets` 評估 template 的每一筆 entry
2. `qualifiedCount == 0` 時回傳可重試的 `SKIP`：`reason = builder.noTargetsReason`、`fields = builder.noTargetsFields(template)`
3. 通過門檻後才 `Utils.deepCopy(template)`，把拷貝與 `targetsByIndex` 交給 `builder.build`
4. `build` 回傳 `SBJ__DynamicPlanDraft` 時，以 `addPlan` 命名、寫入、登記，回傳 `{ success = true, tag = "OK", fields = draft.fields, details = draft.details, planName }`

拷貝擺在目標門檻之後：建構器會把解析後的目標寫進拷貝，而觀察窗內重試的 tick 多半是因為還沒偵測到目標，不該為一份馬上丟掉的拷貝付成本。`builder.retryableReasonSet` 必須收錄 `builder.noTargetsReason`，否則無目標的 operation 會被直接放棄。

### `SBJ__DynamicBuilder`

| 欄位 | 用途 |
|---|---|
| `operationType` | 本 tick 處理哪一型 pending operation、寫哪一張計畫表、登記到哪一個 registry |
| `currentTime` | 觀察窗判定用的劇本時間 |
| `retryableReasonSet` | 讓 operation 留在窗內重試的 reason |
| `noTargetsReason` | 沒有 entry 達標時的 `SKIP` reason |
| `noTargetsFields(template)` | 該 `SKIP` 列的欄位 |
| `build(templateCopy, targetsByIndex)` | 填入拷貝；成功回傳 `SBJ__DynamicPlanDraft`，失敗回傳 `nil` 與 `SBJ__OperationProcessResult` |

`SBJ__DynamicPlanDraft` 帶 `fields`（合併進 OK 列的計數）、`details`（OK 列底下的子列，可省略）與 `buildPlan(planName)`（產生存在該名稱下的 wave 或 matrix）。

---

## `evaluateTargets`

私有函式 `evaluateTargets(config, plannerState, contacts, operationType, template)` 依 descriptor 的 `templateField`（`packages` 或 `fireSupportTasks`）走訪 template，對每一筆呼叫 `TargetingProcess.processTargets(config, plannerState, { contacts, targetConfig = entry.target }, { isFirstWave = template.isFirstWave })`。目標數達到 `entry.target.minTargetCount` 的那筆才進結果。

`processTargets` 的第二個回傳值是追蹤請求。`evaluateTargets` 把**每一筆** entry 的請求收齊（未達門檻的也算），迴圈結束後呼叫一次 `Recon.trackTargets(plannerState.recon, requests)`。recon queue 的寫入因此只發生在 [recon](recon.md)。

回傳兩個值：

| 回傳 | 內容 |
|---|---|
| `targetsByIndex` | 以 template 陣列索引為 key 的目標清單，只有達標的索引存在 |
| `qualifiedCount` | 達標筆數；`tryInsert` 以 `qualifiedCount == 0` 決定是否回傳 `builder.noTargetsReason` |

以索引為 key 是刻意的：建構器隨後用同一份陣列組裝 package / FST，索引穩定對齊；若以名稱為 key，同名 FST 會互相覆蓋。

---

## `addPlan`

私有函式 `addPlan(plannerState, operationType, batchedOp, buildPlan)` 一次做完三件事，回傳生成的名稱：

1. 以 `batchedOp.operation.template.name` 與 `batchedOp.operationBatch.type` 產生唯一名稱，同時檢查 `generatedOperations[operationType]` 與目標計畫表，兩邊都沒撞名才用
2. 呼叫 `buildPlan(planName)` 拿到 wave / matrix，寫進 `descriptor.resolvePlan(plannerState)[planName]`
3. `generatedOperations[operationType][planName] = true`

「生成的名字一定被登記」這個不變式只住在這個函式裡。

### 名稱格式

```text
<templateName>/DYN-<SOURCE>-<NN>
```

| 片段 | 來源 |
|---|---|
| `templateName` | 原樣保留，含波次號，讓下游的 `/N` 解析不受影響 |
| `SOURCE` | `constants.RECON_SOURCE_ABBREVIATIONS[reconType]`，查無則 `string.upper(reconType)`；`reconType` 即 batch 的 `type` |
| `NN` | 從 `01` 起遞增，跳過已登記或已存在於計畫表的名稱 |

範例：`AIR/STRIKE/AB/W/2` + `satellite` → `AIR/STRIKE/AB/W/2/DYN-SAT-01`；同 template 第二次插入得到 `-02`。

---

## Public API

| 函數 | 參數 | 回傳 |
|---|---|---|
| `process(config, plannerState, contacts, builder)` | `SBJ__Config`, `SBJ__StrikePlannerState`, `CMO__Contact[]`, `SBJ__DynamicBuilder` | `SBJ__OperationBatchRunResult` |

未知的 `operationType` 會在 `OperationType.resolve` 內 `error()`，這是程式錯誤，不是執行期狀況。

---

## 寫入副作用

| 路徑 | 行為 |
|---|---|
| `plannerState.air.airTaskingOrder[name]` 或 `plannerState.ground.fireSupportPlan[name]` | `addPlan` 寫入 `buildPlan` 的回傳值，由 descriptor 決定哪一張表 |
| `plannerState.dynamicOperations.generatedOperations[air\|ground][name]` | `addPlan` 登記 |
| `plannerState.dynamicOperations.reconTriggeredOperationBatches` | 由 [operationBatch](operationBatch.md) 依 `tryInsert` 的結果標記或移除 operation |

不碰遊戲狀態；目標評估透過 [targetingProcess](targetingProcess.md) 讀 contacts。

---

## 相關模組

- [operationType](operationType.md) — 提供 `templateField`、`resolvePlan`
- [operationBatch](operationBatch.md) — 觀察窗、重試與放棄；`process` 透過它驅動每個 tick
- [atoBuilder](atoBuilder.md) — 以 `build` 填入 Wave 的 package 與機隊
- [fsemBuilder](fsemBuilder.md) — 以 `build` 填入 FSEM 的 FST 與發射單元
- [targetingProcess](targetingProcess.md) — 目標評估本體
- [系統架構](README.md)
