---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, missing-fields
-- LandingOps Leg Unit Tests
local Leg = require("src.modules.landingOps.leg")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

describe("Leg", function()
  autoRevert(before_each, after_each)

  local NM = constants.METERS_PER_NM
  local frame = { origin = { latitude = 25.0, longitude = 121.0 }, bearing = 0 }
  local BRAKE = { distanceNm = 0.5, speedKt = 5 }

  ---@param alongM number Meters north of the origin
  ---@return table
  local function buildPoint(alongM)
    return LaneGeometry.buildPoint(frame, alongM, 0)
  end

  ---@param alongM number
  ---@return table
  local function buildUnit(alongM)
    local pos = buildPoint(alongM)
    local unit = { guid = "SHIP-1", latitude = pos.latitude, longitude = pos.longitude, holdposition = true, rtbCount = 0 }
    unit.RTB = function(self) self.rtbCount = self.rtbCount + 1 end
    return unit
  end

  ---@param a table
  ---@param b table
  ---@return number
  local function distanceNm(a, b)
    return LaneGeometry.calculateDistanceM(a, b) / NM
  end

  describe("move", function()
    it("should put a brake point the brake distance before the final point of a multi-point course", function()
      local unit = buildUnit(-10 * NM)
      local course = { buildPoint(-8 * NM), buildPoint(-6 * NM), buildPoint(-4 * NM) }

      local finalPoint = Leg.move(unit, course, { speedKt = 14, brake = BRAKE })

      assert.are.equal(4, #unit.course)
      assert.are.same(course[2], unit.course[2])
      local brakePoint = unit.course[3]
      assert.are.equal(5, brakePoint.desiredSpeed)
      assert.is_near(0.5, distanceNm(brakePoint, course[3]), 1e-3)
      assert.is_near(1.5, distanceNm(course[2], brakePoint), 1e-3)
      assert.are.same(course[3], unit.course[4])
      assert.are.same(course[3], finalPoint)
      assert.are.equal(14, unit.manualSpeed)
      assert.is_false(unit.holdposition)
    end)

    it("should brake on the leg from the unit to the point of a one-point course", function()
      local unit = buildUnit(-3 * NM)
      local station = buildPoint(-1 * NM)

      Leg.move(unit, { station }, { speedKt = 14, brake = BRAKE })

      assert.are.equal(2, #unit.course)
      assert.are.equal(5, unit.course[1].desiredSpeed)
      assert.is_near(0.5, distanceNm(unit.course[1], station), 1e-3)
      assert.are.equal(14, unit.manualSpeed)
    end)

    it("should slow down from the waypoint before the final point when the last leg is shorter than the brake", function()
      local unit = buildUnit(-10 * NM)
      local course = { buildPoint(-8 * NM), buildPoint(-0.3 * NM), buildPoint(0) }

      Leg.move(unit, course, { speedKt = 14, brake = BRAKE })

      assert.are.equal(3, #unit.course)
      assert.is_nil(unit.course[1].desiredSpeed)
      assert.are.equal(5, unit.course[2].desiredSpeed)
      assert.are.equal(14, unit.manualSpeed)
    end)

    it("should sail a one-point course at the brake speed when the unit is closer than the brake", function()
      local unit = buildUnit(-0.3 * NM)

      Leg.move(unit, { buildPoint(0) }, { speedKt = 14, brake = BRAKE })

      assert.are.equal(1, #unit.course)
      assert.are.equal(5, unit.manualSpeed)
    end)

    it("should not change the caller's course", function()
      local course = { buildPoint(-8 * NM), buildPoint(-7.8 * NM) }
      local snapshot = { buildPoint(-8 * NM), buildPoint(-7.8 * NM) }

      Leg.move(buildUnit(-10 * NM), course, { brake = BRAKE })

      assert.are.same(snapshot, course)
    end)

    it("should set the course as given when there is no brake", function()
      local unit = buildUnit(-10 * NM)
      local course = { buildPoint(-4 * NM) }

      Leg.move(unit, course)

      assert.are.equal(course, unit.course)
    end)

    it("should teleport the unit to the final point and leave it there with no course", function()
      local setUnit = stub(GameApi, "ScenEdit_SetUnit")
      local unit = buildUnit(-10 * NM)
      local course = { buildPoint(-8 * NM), buildPoint(-4 * NM) }

      local finalPoint = Leg.move(unit, course, { speedKt = 14, brake = BRAKE, isTeleport = true })

      assert.stub(setUnit).was.called_with({
        guid = "SHIP-1", latitude = course[2].latitude, longitude = course[2].longitude,
      })
      assert.is_nil(unit.course)
      assert.are.equal(0, unit.manualSpeed)
      assert.is_false(unit.holdposition)
      assert.are.equal(course[2], finalPoint)
    end)
  end)

  describe("catchUp", function()
    it("should teleport the unit with no course and keep its speed", function()
      local setUnit = stub(GameApi, "ScenEdit_SetUnit")
      local unit = buildUnit(-10 * NM)
      unit.course = { buildPoint(-4 * NM) }
      unit.manualSpeed = 10
      local point = buildPoint(-2 * NM)

      Leg.catchUp(unit, point, true)

      assert.stub(setUnit).was.called_with({ guid = "SHIP-1", latitude = point.latitude, longitude = point.longitude })
      assert.is_nil(unit.course)
      assert.are.equal(10, unit.manualSpeed)
    end)

    it("should leave the unit on its course when it does not teleport", function()
      local setUnit = stub(GameApi, "ScenEdit_SetUnit")
      local unit = buildUnit(-10 * NM)
      local course = { buildPoint(-4 * NM) }
      unit.course = course

      Leg.catchUp(unit, buildPoint(-2 * NM), false)

      assert.stub(setUnit).was_not.called()
      assert.are.equal(course, unit.course)
    end)
  end)

  describe("isAt", function()
    before_each(function()
      stub(GameApi, "Tool_Range", function(guid, point)
        return guid == "NEAR" and 0.05 or 1
      end)
    end)

    it("should be true for a unit within the arrival range", function()
      assert.is_true(Leg.isAt({ guid = "NEAR" }, buildPoint(0), 0.1))
    end)

    it("should be false for a unit outside the arrival range", function()
      assert.is_false(Leg.isAt({ guid = "FAR" }, buildPoint(0), 0.1))
    end)
  end)

  describe("logMissedArrival", function()
    local logStub

    before_each(function()
      logStub = stub(Logger, "log")
      stub(GameApi, "Tool_Range").returns(0.42)
    end)

    it("should log the range to the final point of a unit whose course ran out", function()
      local unit = buildUnit(0)
      unit.course = {}

      Leg.logMissedArrival(unit, buildPoint(0))

      assert.stub(logStub).was.called(1)
      assert.is_truthy(logStub.calls[1].vals[2]:find("rangeNm=0.42", 1, true))
    end)

    it("should not log a unit still sailing its course", function()
      local unit = buildUnit(0)
      unit.course = { buildPoint(0) }

      Leg.logMissedArrival(unit, buildPoint(0))

      assert.stub(logStub).was_not.called()
    end)
  end)

  describe("hold", function()
    it("should stop the unit where it is", function()
      local unit = buildUnit(0)
      unit.holdposition = false
      unit.course = { buildPoint(1000) }
      unit.manualSpeed = 14

      Leg.hold(unit)

      assert.is_nil(unit.course)
      assert.are.equal(0, unit.manualSpeed)
      assert.is_true(unit.holdposition)
    end)
  end)

  describe("recall", function()
    it("should release the hold and send the unit home at the given speed", function()
      local unit = buildUnit(0)
      unit.manualSpeed = 0

      Leg.recall(unit, 14)

      assert.is_false(unit.holdposition)
      assert.are.equal(14, unit.manualSpeed)
      assert.are.equal(1, unit.rtbCount)
    end)

    it("should keep the current speed when no speed is given", function()
      local unit = buildUnit(0)
      unit.manualSpeed = 7

      Leg.recall(unit)

      assert.are.equal(7, unit.manualSpeed)
      assert.are.equal(1, unit.rtbCount)
    end)
  end)
end)
