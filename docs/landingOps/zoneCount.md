# zoneCount — 作戰區單位統計

> 原始碼：`src/modules/landingOps/zoneCount.lua`

**職責**：數作戰區內的單位：空/機降區的敵方可移動設施，以及各區 CAS 範圍內已登陸的紅方單位

---

## 概述

zoneCount 只數東西，不下任何命令。

- **威脅評估**：`countContactsInArea` 數空/機降區內的敵方可移動設施（`FACILITY_MOBILE`）。[coordinator](coordinator.md) 的 `stepWaitingAssault` 用它決定直升機能不能出發
- **登陸統計**：數 `air.attackHelicopter.zone` 內已登陸的紅方單位，類別清單在程式碼的 `LANDED_UNIT_TYPES`
  - `countLandedUnits(zone)` 只數一區。coordinator 的 `stepAssaultLanding` 用 ZBD-05 與 ZTD-05 的數量判定灘頭
  - `countUnitsInEachArea(zones)` 數每一區，`unitStatusUI` 經門面 `LandingOps.countUnitsInEachArea` 顯示

---

## 公開 API

| 函式 | 說明 |
|---|---|
| `countContactsInArea(contacts, area)` | 只數 `FACILITY_MOBILE` |
| `countLandedUnits(zone)` | 一區的登陸單位數，key 為單位類別名稱 |
| `countUnitsInEachArea(zones)` | 各區的登陸單位數，先以區名、再以單位類別名稱為 key |

---

## 設定

| 路徑 | 用途 |
|---|---|
| `zones[].air.attackHelicopter.zone` | 登陸單位統計範圍 |
| `zones[].air.transportHelicopter.zone`、`contactThreshold` | 威脅評估範圍與門檻（門檻由 coordinator 比較） |

---

## 相關模組

- [coordinator](coordinator.md) — 用統計結果推進階段
- [系統架構](README.md)
