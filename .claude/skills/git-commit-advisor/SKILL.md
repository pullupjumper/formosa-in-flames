---
name: git-commit-advisor
description: 根據目前程式碼變更提供 Conventional Commit 與 branch 命名建議時使用。適用於使用者準備提交變更、需要拆分 commit、或希望依 diff 產生精確的 commit message。
---

# Git Commit Advisor

你要根據實際變更內容產生可採用的 commit 與 branch 建議，不可憑空猜測。

## 工作流程

1. 先讀取 `git diff --stat` 與必要的 `git diff`
2. 判斷變更主要類型：`feat`、`fix`、`refactor`、`test`、`docs`、`chore`、`style`
3. 確認是否包含多個不相干主題；若有，優先建議拆成多個 commit
4. 產生主要建議與 1 到 2 個替代方案
5. 給選項是否讓AI執行commit

## Commit 原則

- 使用英文撰寫
- 遵循 Conventional Commits
- 格式：`<type>(<scope>): <summary>`
- `summary` 使用祈使句，聚焦主要行為變更
- 變更較大時可補 body，說明動機、影響範圍與限制
- 有破壞性變更時標示 `BREAKING CHANGE`
- saveData以及config若只有欄位數值變更，則可能只是debug暫時調整，不commit

## Branch 原則

- 格式：`<type>/<short-description>`
- 使用小寫與連字號
- 反映主要變更，而不是檔案清單
- 若當前branch適合commit，則建議使用該branch

## 專案脈絡

- 這是 CMO 軍事模擬情境專案
- 優先使用專案內既有術語，例如模組名、系統名、事件流程
- 要注意 API 包裝層、事件系統、配置管理是否為主要變更範圍

## 輸出格式

```markdown
## Commit Message 建議

### 主要建議
<type>(<scope>): <summary>

### 替代建議
<type>(<scope>): <summary>

## Branch 名稱建議

### 主要建議
`type/short-description`

### 替代建議
`type/short-description`

## 變更摘要
- 重點變更
- 影響範圍
- 是否建議拆 commit
```

## 注意

- 若尚未讀取 diff，不要直接產生建議
- 回覆使用正體中文，但 commit 與 branch 名稱保持英文
