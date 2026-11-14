# arrival.lua

機動車組進入 FP / HA / RL / ATP 陣地時的反應。

> Source: `src/modules/missileSystem/arrival.lua`

責任摘要：解析 `UnitEntersArea` 的 trigger，觀察抵達的單位，向 [rules](rules.md) 要步驟並執行，輸出一份批次日誌。

---

## 概觀

外部只經 [init](init.md) 的 `processArrival` 進來；它依觸發單位陣營組出 `runCtx`（`isAuto`、`hideOnEnterHA`、`hideTransloaderOnRLNoMeeting`），再呼叫 `Arrival.process`。

`POSITIONS` 是唯一依陣地分的表，每個陣地有 `observe`、`evaluate`、`steps` 三項。先用 `GroundStateStore.findUnitSystem` 找出追蹤這個單位的啟用系統（找不到就結束），只對那一個系統走同一個模式：

1. **觀察**：`observe(ctx)` 回傳完整觀察或 nil（FP：發射車 state；HA：`SBJ__HideAreaObservation`；RL：`Meeting.resolveReloadPair`；ATP：`SBJ__AmmunitionTransferPointObservation`）。`ctx`（`systemConfig`、`systemState`、`unit`、`runCtx`）建好後沒人寫。同系統內角色不符（補給車進 HA、發射車進 ATP）或單位沒有 config descriptor 時，HA / ATP 觀察回 nil，不做事。
2. **判斷**：`evaluate(runCtx, observation)` 是 Rules 對應陣地的函式，條件見 [rules](rules.md)。
3. **執行**：`Shared.executeSteps` 依步驟呼叫該陣地的 handler，每個 handler 經 [transitions](transitions.md) 記錄狀態、需要時呼叫 `Concealment.hideUnit`，回傳一列 log。`system=` 由 `process` 補上。

---

## 主要機制

1. 由 `resolvePositionType(event)` 從 trigger description（`Arrive in (FP|HA|RL|ATP) ` 前綴）解析位置代碼；不認得的代碼直接結束，不丟接觸、不輸出 log。
2. 非 FP 事件會先 `dropUnitContact`，降低非必要接觸資訊。
3. HA：彈量足就掩蔽。自動模式下低彈但補給還可能的發射車改成 `SET_STATIC`，讓定時循環在收車倒數後送它去 RL，不會停在 `REPOSITIONING`；補給已不可能就照樣掩蔽。HA 觀察因此帶 `pair` 與 `hasTransloaderState`。
4. RL 或 ATP 沒會合時，`SET_STATIC` 把狀態改成 `STATIC`、清掉裝填計時，不動移動設定；手動模式另把 WCS 設成 `HOLD`。自動模式下，不是目的地的 RL 或 ATP 算路過，完全不處理（規則見 `rules.md`），所以往 FP 途中經過也不會改到狀態。FP 與 HA 同理：自動模式下，目的地不是該類型、或不是自己作戰區的 FP / HA 都算路過，不停車也不掩蔽。

```mermaid
flowchart TD
    A[process] --> B{resolvePositionType}
    B -->|FP/HA/RL/ATP| C[findUnitSystem]
    B -->|其他| Z([結束])
    C --> D[POSITIONS.observe]
    D --> E[POSITIONS.evaluate<br/>Rules.evaluate*Arrival]
    E --> F[Shared.executeSteps<br/>Transitions + Concealment]
    F --> G[report.add]
```

---

## Public API

| 函式 | 參數 | 回傳 | 說明 |
|---|---|---|---|
| `process` | `params: SBJ__ArrivalParams` | `nil` | 解析位置、分派 handler、輸出日誌；只由 `init.lua` 的 `processArrival` 呼叫 |

---

## 日誌輸出

`position` 來自 event trigger，整批相同，因此放在 header 而非每一行：

```
[missileSystem] side=China: Position event mode=auto position=RL | total=2 ok=1 warn=1
  [OK]   system=SRBM unit=SRBM-FU-1 state=RELOAD action=reload_started startedAt=3600 triggerUnit=SRBM-RU-1
  [WARN] system=SRBM unit=SRBM-RU-2 action=transloader_concealment_failed pairedLauncher=SRBM-FU-2
         area=OPAREA-1 reason=no_buildings_in_mask
```

**行為變更：**此函式原本只要批次中出現任何 `WARN`／`FAIL`／`ERROR`，就把**整份** summary（含成功行）送 `Logger.warn`。改成 per-row 之後兩個 WARN（`concealment_failed`／`transloader_concealment_failed`）落在 info log，因此受 `config.logging.modules[missileSystem].verbose` 管控（目前為 `true`）。

---

## 相關模組

- [rules](rules.md)
- [init](init.md)
- [transitions](transitions.md)
- [meeting](meeting.md)
- [ammo](ammo.md)
- [concealment](concealment.md)
