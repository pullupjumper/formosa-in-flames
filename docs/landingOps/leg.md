# leg — 船艇航線、減速點與到點判斷

> 原始碼：`src/modules/landingOps/leg.lua`

**職責**：landingOps 裡所有船艇「照航線開過去、之後判斷到了沒」只用這一種寫法

---

## 為什麼要減速點

船艇以巡航速度開到最後航點時，常停在 `arrivalNm` 外，到點判斷就永遠不成立。`Leg.move` 在最後一段（前一個航點到最後航點；只有一個航點時從單位目前位置算起）離最後航點 `brake.distanceNm` 處插一個減速點，`desiredSpeed = brake.speedKt`，讓單位慢下來、停得比較近。

- 最後一段比 `brake.distanceNm` 短：不插點，改把減速速度設在倒數第二個航點；只有一個航點時直接把 `manualSpeed` 設成減速速度
- 航點是複製的，不改呼叫端傳進來的航線（RoutePlanner 會快取 `sweepCourse` 等航線）
- 回傳值是原本的最後航點，不是減速點；存進 state 的 `finalPoint` 都用這個

## 公開 API

瞬移只在這裡做。呼叫端只把 [debugFlow](debugFlow.md) 的判斷結果傳進來，不自己選 jump 或 move。

| 函式 | 說明 |
|---|---|
| `move(unit, course, opts)` | 解除 hold、設航線（含減速點）與 `manualSpeed`；`opts.isTeleport` 時直接瞬移到最後航點，清掉航線、`manualSpeed = 0` |
| `catchUp(unit, point, isTeleport)` | 給已經上路的單位用（上一輪才 launch 的舟艇、SAG 裡的船）。`isTeleport` 時瞬移到 `point`、清掉航線，速度不變；否則不動。還在母艦上的單位不能瞬移，所以 launch 那一輪只能 `move`，下一輪才補這一步 |
| `isAt(zoneState, guid, finalPoint, arrivalNm)` | 單位還在且在 `arrivalNm` 內 |
| `logMissedArrival(unit, finalPoint)` | 航線已走完卻沒到點時，記一筆 `course_ended_short` 與實際距離 `rangeNm`（`shipMovement` tag），調減速值用 |
| `hold(unit)` | 清掉航線、`manualSpeed = 0`、`holdposition = true` |
| `recall(unit, speedKt?)` | 解除 hold、可選設定速度、`RTB` |

## 設定

| 路徑 | 用在 |
|---|---|
| `formation.brake` | 艦隊開往等待區、LST 開往就位點、SAG、駁船與 RORO |
| `assaultBoat.brake` | 衝鋒舟到 S_lane |
| `hovercraft.brake` | 氣墊船到停車位 |
| `seaMine.brake` | Type 082 掃雷航線終點 |

SAG 是 group，group 航點上的 `desiredSpeed` 在 CMO 裡是否生效尚未驗證。
