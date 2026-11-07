# concealment.lua

MASK 區建築隱蔽控制模組。

> Source: `src/modules/missileSystem/concealment.lua`

責任摘要：利用 CMO `cargo` 裝載/卸載機制，實作機動車組的隱藏與出掩蔽。

---

## 概觀

`concealment.lua` 透過 `unitsInArea` 於 `operationalArea.mask.area` 搜尋可用建築物，並配合 [`CargoProxy.loadCargo`](cargoProxy.md) 將機動車組轉成 cargo proxy 載入建築，模擬進掩體、建築隱蔽。

當機動車組需要再次機動時，`moveFromHideArea` 會掃描 mask 內建築 cargo，找到對應 GUID 後卸載。

此模組不決定何時隱蔽，時機由 `arrival.lua`、`init.lua` 與 `cycle.lua` 流程控制。

---

## 主要機制

以下三個 helper 都是私有函式（`local function`），只經 `hideUnit` / `moveFromHideArea` 使用：

- `findBuildingsInMaskArea`: 只篩選己方 `BUILDING_SURFACE` 且 `PLATFORMS.BUILDING`。
- `selectRandomBuilding`: 只從未占用建築中隨機挑選。
- `isHideSiteOccupied`: 支援「檢查任意占用」與「檢查指定 GUID 占用」。

```mermaid
flowchart TD
    A[hideUnit] --> B[findBuildingsInMaskArea]
    B --> C[selectRandomBuilding]
    C --> D[CargoProxy.loadCargo]

    E[moveFromHideArea] --> F[findBuildingsInMaskArea]
    F --> G[isHideSiteOccupied by GUID]
    G --> H[ScenEdit_UnloadCargo]
```

---

## Public API

| 函式 | 參數 | 回傳 | 說明 |
|---|---|---|---|
| `moveFromHideArea` | `unitState, unit` | `boolean, table?` | 卸載離開建築 |
| `hideUnit` | `unitState, unit, weaponDBID?` | `boolean, table?` | 挑選未占用建築並經 `CargoProxy.loadCargo` 載入隱蔽；`weaponDBID` 只有發射車傳（來自 config descriptor） |
| `addWarehouses` | `sideName, operationalArea` | `boolean` | 在每個 `warehousePoints` 放一棟 `WAREHOUSE/<oparea>/<idx>` |
| `removeWarehouses` | `operationalAreas, sideName` | `integer, boolean` | 刪掉這些作戰區 mask 內的所有建築，回傳刪除數與是否全部成功 |

失敗時第二個回傳值是 log 欄位表而非散文訊息，呼叫端直接併進自己的 row：

| `reason` | 附帶欄位 | 情境 |
|---|---|---|
| `no_buildings_in_mask` | `area` | `findBuildingsInMaskArea` 回 nil |
| `no_available_building` | `area` | 有建築但全數已被占用 |

`no_buildings_in_mask` 目前合併了兩種原因（side 查不到、`mask.area` 未設定）；要區分需改 `findBuildingsInMaskArea` 的回傳形狀。

---

## 相關模組

- [cargoProxy](cargoProxy.md) — `hideUnit` 把機動車組轉成 cargo proxy 的實作
- [shared](shared.md)
- [init](init.md)
- [cycle](cycle.md)
