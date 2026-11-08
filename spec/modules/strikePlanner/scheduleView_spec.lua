---@diagnostic disable: need-check-nil, assign-type-mismatch, param-type-mismatch, missing-fields
-- ScheduleView Unit Tests
local ScheduleView = require("src.modules.strikePlanner.scheduleView")
local Utils = require("src.utils.utils")

describe("ScheduleView", function()
  local TAKEOFF = "2027-06-09 06:00:00"
  local RECON_END = "2027-06-09 08:00:00"
  local WINDOW_SEC = 1800

  ---@param overrides? table
  ---@return table
  local function buildParams(overrides)
    local params = { reconQueue = {}, operationBatches = {}, windowSec = WINDOW_SEC, currentTime = 123 }
    for k, v in pairs(overrides or {}) do params[k] = v end
    return params
  end

  it("should pass the current time through", function()
    assert.are.equal(123, ScheduleView.build(buildParams()).currentTime)
  end)

  it("should give a UAV entry its takeoff and end times as unix timestamps", function()
    local data = ScheduleView.build(buildParams({
      reconQueue = { {
        type = "UAV", templateId = "WZ8_RECON_ISLAND", reconObjectiveId = "ISLAND",
        takeoffTime = TAKEOFF, endTime = RECON_END,
        hasLaunched = true, isFinished = false, hasScheduledOperations = false, unitGUID = "uav-1",
      } },
    }))

    local entry = data.reconEntries[1]
    assert.are.equal("WZ8_RECON_ISLAND", entry.label)
    assert.are.equal(Utils.parseDatetimeToTimestamp(TAKEOFF), entry.startTime)
    assert.are.equal(Utils.parseDatetimeToTimestamp(RECON_END), entry.endTime)
    assert.is_true(entry.hasLaunched)
    assert.are.equal("uav-1", entry.unitGUID)
  end)

  it("should leave a satellite pass without a start time and label it by objective", function()
    local data = ScheduleView.build(buildParams({
      reconQueue = { {
        type = "satellite", reconObjectiveId = "AIRBASES", endTime = RECON_END,
        isFinished = true, hasScheduledOperations = true,
      } },
    }))

    local entry = data.reconEntries[1]
    assert.are.equal("AIRBASES", entry.label)
    assert.is_nil(entry.startTime)
    assert.is_true(entry.hasScheduledOperations)
  end)

  it("should open a batch window after its delay and close it one window later", function()
    local data = ScheduleView.build(buildParams({
      operationBatches = { {
        time = RECON_END, type = "satellite", delay = 600, executed = false,
        operations = {
          { type = "air", executed = true, template = { name = "AIR/STRIKE/AB/W/1" } },
          { type = "ground", executed = false, template = { name = "FSEM/1" } },
        },
      } },
    }))

    local batch = data.operationBatches[1]
    local reconTime = Utils.parseDatetimeToTimestamp(RECON_END)
    assert.are.equal(reconTime, batch.reconTime)
    assert.are.equal(reconTime + 600, batch.triggerTime)
    assert.are.equal(reconTime + 600 + WINDOW_SEC, batch.windowEndTime)
    assert.is_false(batch.isExecuted)
    assert.are.same({
      { type = "air", name = "AIR/STRIKE/AB/W/1", isExecuted = true },
      { type = "ground", name = "FSEM/1", isExecuted = false },
    }, batch.operations)
  end)
end)
