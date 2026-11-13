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
    local params = {
      reconQueue = {},
      operationBatches = {},
      windowSec = WINDOW_SEC,
      airTaskingOrder = {},
      fireSupportPlan = {},
      generatedOperations = { air = {}, ground = {} },
      currentTime = 123,
    }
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
          { type = "air", executed = true, template = { name = "AIR/STRIKE/AB/W/1" }, planName = "AIR/STRIKE/AB/W/1/DYN-SAT-01" },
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
      { type = "air", name = "AIR/STRIKE/AB/W/1", isExecuted = true, planName = "AIR/STRIKE/AB/W/1/DYN-SAT-01" },
      { type = "ground", name = "FSEM/1", isExecuted = false },
    }, batch.operations)
  end)

  it("should list ATO waves earliest takeoff first with each role's takeoff", function()
    local data = ScheduleView.build(buildParams({
      airTaskingOrder = {
        ["LATE"] = { isActivated = true, hasLaunched = false, packages = {
          { hasLaunched = false, striker = { startTime = "2027-06-09 10:00:00" } },
        } },
        ["EARLY/DYN-SAT-01"] = { isActivated = true, hasLaunched = true, packages = {
          {
            hasLaunched = true,
            loadoutStatus = { expectedReadyTime = 500 },
            tanker = {
              startTime = "2027-06-09 06:30:00",
              missionCreationParams = { { name = "TANKER-1" }, { name = "TANKER-2" } },
            },
            striker = { startTime = TAKEOFF, missionCreationParams = { name = "STRIKE-1" } },
          },
        } },
      },
      generatedOperations = { air = { ["EARLY/DYN-SAT-01"] = true }, ground = {} },
    }))

    assert.are.same({ "EARLY/DYN-SAT-01", "LATE" }, { data.airWaves[1].name, data.airWaves[2].name })
    local early = data.airWaves[1]
    assert.is_true(early.isGenerated)
    assert.is_false(data.airWaves[2].isGenerated)
    assert.are.same({
      label = "STRIKE-1",
      hasLaunched = true,
      readyTime = 500,
      roles = {
        { role = "tanker", missionName = "TANKER-1, TANKER-2", startTime = Utils.parseDatetimeToTimestamp("2027-06-09 06:30:00") },
        { role = "striker", missionName = "STRIKE-1", startTime = Utils.parseDatetimeToTimestamp(TAKEOFF) },
      },
    }, early.packages[1])
    assert.are.equal("Package 1", data.airWaves[2].packages[1].label)
  end)

  it("should list fire support matrices with each task's fire time", function()
    local data = ScheduleView.build(buildParams({
      fireSupportPlan = {
        ["GND/1/DYN-UAV-01"] = {
          isActivated = true, allLaunchersInPosition = false, isFinished = false,
          fireSupportTasks = {
            { name = "FST-1", missileSystemType = "PHL16", startTime = RECON_END, isFinished = true },
          },
        },
      },
      generatedOperations = { air = {}, ground = { ["GND/1/DYN-UAV-01"] = true } },
    }))

    assert.are.same({
      name = "GND/1/DYN-UAV-01",
      isGenerated = true,
      isActivated = true,
      allLaunchersInPosition = false,
      isFinished = false,
      tasks = {
        { name = "FST-1", missileSystemType = "PHL16", startTime = Utils.parseDatetimeToTimestamp(RECON_END), isFinished = true },
      },
    }, data.fireSupportMatrices[1])
  end)
end)
