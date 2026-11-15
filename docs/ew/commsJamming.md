# commsJamming — 通訊干擾

> 原始碼：`src/modules/ew/commsJamming.lua`

**職責**：中國電戰機對台灣 IADS 雷達/SAM 實施通訊干擾，並監控台灣空軍飛機通訊品質

---

## 概述

commsJamming 模擬電子戰中的通訊干擾作戰。系統每 1 分鐘觸發一次，由中國空中電戰機（Y-9、J-15D、J-16D）對台灣 IADS 下轄的 SAM/雷達實施通訊干擾，同時評估台灣飛機的通訊品質，通訊品質低於門檻時強制 RTB。

干擾模式（全向/指向）由 `HIT_RULES` 表決定是否打中；每個 SAM/雷達只用一個欄位 `jammedTicks` 記錄是否斷訊。

---

## 通訊等級計算

通訊等級（commsLevel）決定單元是否能維持有效通訊，由四個因素加總：

```
commsLevel = initialComms + jammerImpact + AEWSupport + ROCCSupport
```

| 因素 | 計算方式 | 說明 |
|---|---|---|
| `initialComms` | 固定值 (-20) | 干擾基底（負值） |
| `jammerImpact` | `baseJammingPower + distance^distanceExponent` | 所有空中干擾機的累積影響 |
| `AEWSupport` | 依距離分類查表 + 隨機偏差 | 所有空中 AEW 的通訊支援加成 |
| `ROCCSupport` | 依距離分類查表 + 隨機偏差 | 僅取第一個有效 ROCC 的支援 |

干擾機、空中 AEW 與第一個有效 ROCC 每個 tick 只查一次，所有台灣飛機共用。AEW 與 ROCC 都用 `supportAt` 與同一張 `aewSupport` 表。

距離分類（`distanceThresholds`）：

| 分類 | 距離門檻 (nm) | AEW 加成 |
|---|---|---|
| close | < 100 | 400 |
| medium | < 200 | 350 |
| far | < 300 | 250 |
| distant | < 400 | 150 |

---

## 干擾模式

`config.red.commsJamming.mode` 選擇 `HIT_RULES` 裡的一條規則。規則只回答「這台干擾機有沒有打中這個單位」：

| 模式 | 判定邏輯 |
|---|---|
| `omnidirectional` | `sqrt(1 - (distance^base / range^range))` > `random()/2` |
| `directional` | 距離 < `random(75,100)` 且航向偏差 < `random(12,18)` |

全向模式計算效果值（0-1），與隨機值比較決定是否干擾成功。指向模式同時檢查距離與干擾機航向對準目標的角度偏差。

---

## 干擾狀態機

每個被追蹤的 SAM/雷達（`SBJ__RadarState`）只有一個欄位 `jammedTicks`：`nil` 表示通訊正常，數字 n 表示這次斷訊已持續 n 個 tick。

```mermaid
stateDiagram-v2
    [*] --> Ready: jammedTicks = nil
    Ready --> Jammed: 干擾機打中<br>jammedTicks = 1
    Ready --> Ready: 沒打中（resisted）
    Jammed --> Jammed: jammedTicks <= random(recoveryTime)<br>jammedTicks++
    Jammed --> Ready: jammedTicks > random(recoveryTime)
```

每個 tick 依序：

1. `rollRecovery`：斷訊中的單位擲一次 `recoveryTime`，決定繼續斷訊或恢復。
2. `processJammingCycle`：每台干擾機依距離試最近的 `limit` 個單位。已斷訊的單位記為 skipped。剛恢復的單位在同一個 tick 可以再被打中。
3. 每個單位寫一次引擎：`ScenEdit_SetUnit({ outofcomms = jammedTicks ~= nil })`。引擎狀態若被別處改掉，這一步會改回來。

沒有冷卻期。控制面板的「OUT OF COMMS」由 `jammedTicks ~= nil` 算出。

---

## 主要執行流程

```mermaid
flowchart TD
    START["processCommsJamming()"]
    FIND_J["findJammers()<br>取得空中電戰機"]
    FIND_T["findSAMAndRadar()<br>從 IADS 蒐集目標"]
    RECOVER["rollRecovery()<br>斷訊單位擲恢復"]
    CYCLE["processJammingCycle()"]
    SORT["依距離排序目標"]
    LIMIT["限制處理數 ≤ config.limit"]
    STRATEGY["HIT_RULES[mode]<br>判定是否打中"]
    STATE["tryJam()<br>打中就開始斷訊"]
    SYNC["每個單位寫一次 outofcomms"]
    AIRCRAFT["processAircraftComms()"]
    LEVEL["getCommsLevel()<br>計算飛機通訊等級"]
    RTB{"commsLevel <<br>commsThreshold?"}
    FORCE_RTB["強制 RTB"]
    LOG["report.emit()<br>批次報告"]

    START --> FIND_J
    START --> FIND_T
    FIND_J --> RECOVER
    FIND_T --> RECOVER
    RECOVER --> CYCLE
    CYCLE --> SORT
    SORT --> LIMIT
    LIMIT --> STRATEGY
    STRATEGY --> STATE
    STATE --> SYNC
    SYNC --> AIRCRAFT
    AIRCRAFT --> LEVEL
    LEVEL --> RTB
    RTB -->|是| FORCE_RTB
    RTB -->|否| LOG
    FORCE_RTB --> LOG
```

---

## 目標蒐集

`findSAMAndRadar` 遍歷 IADS 結構蒐集所有防空單元：

```
saveData.blue.iads
├── rocc → sam[] + radar[]
└── taaoc → sam[]
```

結果以 `table<guid, RadarContext>` 形式回傳，避免重複（同一 GUID 只保留一次）。

---

## 公開 API

| 函數 | 說明 |
|---|---|
| `processCommsJamming(commsJammingConfig, saveData)` | 主入口：執行干擾循環、通訊恢復、飛機品質監控 |
| `init(config, saveData)` | 初始化干擾機與台灣目標機 Context（掃描 Y-9/J-15D/J-16D）；目標機另可用 `updateTargetAircraft` 重登 |

---

## 相關模組

- [gnssJamming](gnssJamming.md) — 同屬 EW 子系統的 GNSS 干擾
- [sigint](sigint.md) — 同屬 EW 子系統的情報蒐集
- `integratedAirDefenseSystem` — 提供干擾目標（IADS 結構中的 SAM/Radar）
- [系統架構](README.md)
