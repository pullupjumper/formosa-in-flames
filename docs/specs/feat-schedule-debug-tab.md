# feat/schedule-debug-tab

## 目標

除錯偵察和動態作戰的時間很難。偵察排程在 `saveData.red.recon.queue`，偵察觸發的作戰批次在 `saveData.red.dynamicOperations.reconTriggeredOperationBatches`。現在只能翻 log 對時間。

目標：控制面板加一個 Schedule tab，用時間軸畫出這兩份資料，一眼看出偵察何時飛、批次何時觸發、作戰有沒有在觀察窗內執行。

## 要做到的行為

- 只有編輯模式（`config.isEditMode`）才有 Schedule tab。遊玩模式不顯示，Lua 也不計算資料。
- 紅藍兩邊的控制面板都顯示，內容都是中國的資料。
- 偵察：UAV 畫起飛到結束的長條；衛星和 SIGINT 沒有起飛時間，畫在結束時間的菱形。顏色分 scheduled / active / finished。
- 批次：偵察完成的菱形，接 delay 線，再接觀察窗長條（`time + delay` 到 `+ observationWindowSec`）。顏色分 waiting / in-window / expired / executed。
- 批次下每個作戰一列，在觸發時間畫點：已執行綠色，窗內未執行橘色，過期未執行紅色。已放棄的作戰不在批次裡，所以不會出現。
- 紅色直線標出開面板時的遊戲時間。
- 縮放 1x / 2x / 4x / 8x，可左右捲動；點一列會在下方顯示詳細欄位。
- 觸發時間的計算和 `OperationBatch` 執行時共用 `OperationBatch.resolveTriggerTime`，畫面和實際邏輯不會不一致。

## 不做

- 不能在畫面上修改排程。只讀。
- 不即時更新。資料是開面板當下的快照。

## 驗收

- 編輯模式打開控制面板，有 Schedule tab，時間軸和 saveData 對得上；遊玩模式沒有這個 tab。
- Lua：`busted --lua=luajit spec`、`bash bin/build.sh -c -n -l -i` 沒有新增警告。
- 前端：`npm test`、`npm run lint` 通過。
