---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps MapOverlay Unit Tests
local MapOverlay = require("src.modules.landingOps.mapOverlay")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local GameApi = require("src.utils.gameApi")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

describe("MapOverlay", function()
  autoRevert(before_each, after_each)

  local ORIGIN = { latitude = 25.0, longitude = 121.0 }
  local BEARING = 90
  local WATER_WIDTH_M = 300
  local BEACH_WIDTH_M = 50
  local LANES_ONLY = { lanes = true, seaMinefield = false }

  ---@type table<string, {latitude: string, longitude: string}>
  local referencePoints

  before_each(function()
    referencePoints = {
      ["OB-1"] = { latitude = "25.10", longitude = "121.10" },
      ["OB-2"] = { latitude = "25.20", longitude = "121.20" },
      ["LM-1"] = { latitude = "25.30", longitude = "121.30" },
      ["SM-1"] = { latitude = "25.40", longitude = "120.90" },
    }
    stub(GameApi, "ScenEdit_GetReferencePoint", function(opts)
      assert.are.equal(constants.SIDES.BLUE, opts.side)
      return referencePoints[opts.name]
    end)
  end)

  ---@return table
  local function buildConfig()
    return {
      red = {
        amphibOps = {
          seaMine = { cellSizeM = WATER_WIDTH_M },
          obstacle = { cellSizeM = BEACH_WIDTH_M },
          zones = {
            {
              name = "Alpha",
              landing = { obstacleArea = { "OB-1", "OB-MISSING", "OB-2" }, landMinefieldArea = { "LM-1" }, minefield = { area = { "SM-1" } } },
            },
          },
        },
      },
    }
  end

  ---@param lanes? table
  ---@return table
  local function buildSaveData(lanes)
    return { red = { amphibOps = { zoneStates = { Alpha = { lanes = lanes } } } } }
  end

  ---@return table
  local function buildLanes()
    local frame = { origin = ORIGIN, bearing = BEARING }
    return {
      origin = ORIGIN,
      bearing = BEARING,
      waterLanes = {
        {
          id = "W1",
          deployPoint = LaneGeometry.buildPoint(frame, -12000, 0),
          assaultPoint = LaneGeometry.buildPoint(frame, -2000, 0),
          beachLanes = {
            {
              id = "W1-B1",
              assaultPoint = LaneGeometry.buildPoint(frame, -2000, -60),
              endPoint = LaneGeometry.buildPoint(frame, 400, -60),
              rallyPoint = LaneGeometry.buildPoint(frame, 900, -60),
              phase = constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED,
            },
          },
        },
      },
    }
  end

  it("carries each area point's reference point name and numeric coordinates, skipping missing points", function()
    local overlays = MapOverlay.build(buildConfig(), buildSaveData(), LANES_ONLY)

    assert.are.equal(1, #overlays)
    assert.are.equal("Alpha", overlays[1].name)
    assert.same({
      { rpName = "OB-1", latitude = 25.10, longitude = 121.10 },
      { rpName = "OB-2", latitude = 25.20, longitude = 121.20 },
    }, overlays[1].obstacleArea)
    assert.same({ { rpName = "LM-1", latitude = 25.30, longitude = 121.30 } }, overlays[1].landMinefieldArea)
  end)

  it("returns no lanes before mine clearing has built them", function()
    local overlays = MapOverlay.build(buildConfig(), buildSaveData(nil), LANES_ONLY)

    assert.same({}, overlays[1].lanes)
  end)

  it("returns no lanes when the side does not see them", function()
    local overlays = MapOverlay.build(buildConfig(), buildSaveData(buildLanes()), { lanes = false, seaMinefield = false })

    assert.same({}, overlays[1].lanes)
    assert.are.equal(2, #overlays[1].obstacleArea)
  end)

  it("draws the sea minefield only for the side that sees it", function()
    local hidden = MapOverlay.build(buildConfig(), buildSaveData(), LANES_ONLY)
    local shown = MapOverlay.build(buildConfig(), buildSaveData(), { lanes = false, seaMinefield = true })

    assert.same({}, hidden[1].seaMinefieldArea)
    assert.same({ { rpName = "SM-1", latitude = 25.40, longitude = 120.90 } }, shown[1].seaMinefieldArea)
  end)

  it("draws a water lane and its beach lanes as four-corner rectangles, beach lanes carrying their phase", function()
    local overlays = MapOverlay.build(buildConfig(), buildSaveData(buildLanes()), LANES_ONLY)
    local lanes = overlays[1].lanes

    assert.are.equal(2, #lanes)
    assert.are.equal("W1", lanes[1].id)
    assert.are.equal("water", lanes[1].kind)
    assert.are.equal(4, #lanes[1].corners)
    assert.is_nil(lanes[1].phase)
    assert.are.equal("W1-B1", lanes[2].id)
    assert.are.equal("beach", lanes[2].kind)
    assert.are.equal(4, #lanes[2].corners)
    assert.are.equal(constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED, lanes[2].phase)
  end)

  ---@param corners CMO__Location[]
  ---@return number # Deepest along-track distance of the corners
  local function calculateFarAlongM(corners)
    local frame = { origin = ORIGIN, bearing = BEARING }
    local far = -math.huge
    for _, corner in ipairs(corners) do
      far = math.max(far, (LaneGeometry.projectPoint(frame, corner)))
    end
    return far
  end

  it("stops a beach lane short of the land minefield until its mines are cleared", function()
    local lanes = MapOverlay.build(buildConfig(), buildSaveData(buildLanes()), LANES_ONLY)[1].lanes

    assert.is_near(400, calculateFarAlongM(lanes[2].corners), 0.01)
  end)

  it("extends an open beach lane across the land minefield to its rally row", function()
    local plan = buildLanes()
    plan.waterLanes[1].beachLanes[1].phase = constants.BEACH_LANE_PHASES.OPEN
    local lanes = MapOverlay.build(buildConfig(), buildSaveData(plan), LANES_ONLY)[1].lanes

    assert.is_near(900, calculateFarAlongM(lanes[2].corners), 0.01)
  end)

  it("sizes lanes by their configured widths", function()
    local lanes = MapOverlay.build(buildConfig(), buildSaveData(buildLanes()), LANES_ONLY)[1].lanes
    local frame = { origin = ORIGIN, bearing = BEARING }

    local _, waterLeft = LaneGeometry.projectPoint(frame, lanes[1].corners[1])
    local _, waterRight = LaneGeometry.projectPoint(frame, lanes[1].corners[2])
    local _, beachLeft = LaneGeometry.projectPoint(frame, lanes[2].corners[1])
    local _, beachRight = LaneGeometry.projectPoint(frame, lanes[2].corners[2])

    assert.is_near(WATER_WIDTH_M, waterRight - waterLeft, 0.01)
    assert.is_near(BEACH_WIDTH_M, beachRight - beachLeft, 0.01)
  end)
end)
