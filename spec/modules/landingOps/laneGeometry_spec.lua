---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps LaneGeometry Unit Tests
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local constants = require("src.core.constants")

describe("LaneGeometry", function()
  local ORIGIN = { latitude = 25.0, longitude = 121.0 }
  local BEARING = 150

  ---@param overrides? table
  ---@return SBJ__RouteConfig
  local function buildRouteConfig(overrides)
    local routeConfig = {
      deployLineNm = 12,
      launchLineNm = 3,
      assaultLineNm = 2,
      waterLaneSpacingM = 750,
      waterLaneMinSpacingM = 500,
      waterLaneMaxSpacingM = 1000,
      beachLaneOffsetsM = { -180, -60, 60, 180 },
      shoreStandoffM = 100,
      columnSpacingM = 100,
      queueDepth = 5,
      queueSpacingM = 50,
      laneTieNm = 0.5,
      arrivalNm = 0.1,
    }
    if overrides then
      for k, v in pairs(overrides) do routeConfig[k] = v end
    end
    return routeConfig
  end

  ---@param count integer
  ---@return SBJ__LanePlanState
  local function buildLanes(count)
    return LaneGeometry.buildLanes({
      origin = ORIGIN,
      bearing = BEARING,
      count = count,
      inlandDepthM = 400, exitDepthM = 700, rallyDepthM = 1700,
      areaMarginM = 60,
      routeConfig = buildRouteConfig(),
    })
  end

  local frame = { origin = ORIGIN, bearing = BEARING }

  ---@param pos CMO__Location
  ---@return number along
  ---@return number lateral
  local function project(pos)
    return LaneGeometry.projectPoint(frame, pos)
  end

  ---@param corners CMO__Location[]
  ---@return number minAlong
  ---@return number maxAlong
  ---@return number minLateral
  ---@return number maxLateral
  local function measureExtent(corners)
    local minAlong, maxAlong, minLateral, maxLateral = math.huge, -math.huge, math.huge, -math.huge
    for _, corner in ipairs(corners) do
      local along, lateral = project(corner)
      minAlong, maxAlong = math.min(minAlong, along), math.max(maxAlong, along)
      minLateral, maxLateral = math.min(minLateral, lateral), math.max(maxLateral, lateral)
    end
    return minAlong, maxAlong, minLateral, maxLateral
  end

  describe("buildPoint", function()
    it("should round-trip along and lateral meters through projectPoint", function()
      local along, lateral = project(LaneGeometry.buildPoint(frame, -3000, 250))

      assert.is_near(-3000, along, 0.01)
      assert.is_near(250, lateral, 0.01)
    end)
  end)

  describe("mine cells", function()
    -- One corridor per water lane and per beach lane, cells 50 m long from end to end
    it("should cut each water and beach lane into 50 m cells", function()
      local lanes = buildLanes(1)
      local corridors = LaneGeometry.buildMineCorridors(lanes, 50)

      assert.are.equal(5, #corridors)
      -- water lane: deploy line 12 nm to assault line 2 nm = 18520 m
      assert.are.equal(371, #corridors[1].cells)
      -- beach lane: assault line 2 nm to S_lane 100 m = 3604 m
      assert.are.equal(73, #corridors[2].cells)
      assert.are.equal(4, #corridors[1].cells[1].corners)
    end)

    it("should shape each cell as a 50 m square around the lane center line", function()
      local corridors = LaneGeometry.buildMineCorridors(buildLanes(1), 50)
      local corridor = corridors[1]

      local minAlong, maxAlong, minLateral, maxLateral = measureExtent(corridor.cells[1].corners)

      assert.is_near(corridor.alongMin, minAlong, 0.01)
      assert.is_near(corridor.alongMin + 50, maxAlong, 0.01)
      assert.is_near(-25, minLateral, 0.01)
      assert.is_near(25, maxLateral, 0.01)
    end)

    it("should order the four corners of a cell around its square", function()
      local corridor = LaneGeometry.buildMineCorridors(buildLanes(1), 50)[1]
      local corners = corridor.cells[2].corners
      local start = corridor.alongMin + 50

      local expected = { { start, -25 }, { start, 25 }, { start + 50, 25 }, { start + 50, -25 } }
      for i, corner in ipairs(corners) do
        local along, lateral = project(corner)
        assert.is_near(expected[i][1], along, 0.01)
        assert.is_near(expected[i][2], lateral, 0.01)
      end
    end)

    it("should end the last cell at the lane end, not past it", function()
      local corridor = LaneGeometry.buildMineCorridors(buildLanes(1), 50)[2]
      local lastCell = corridor.cells[#corridor.cells]

      local minAlong, maxAlong = measureExtent(lastCell.corners)

      -- 3604 m beach lane is not a multiple of 50 m, so the last cell is the 4 m remainder
      assert.is_near(corridor.alongMax, maxAlong, 0.01)
      assert.is_near(corridor.alongMax - 4, minAlong, 0.01)
    end)

    it("should find the cell of an off-center beach lane by its own lateral offset", function()
      local corridors = LaneGeometry.buildMineCorridors(buildLanes(1), 50)
      local beachCorridor = corridors[2]
      local pos = LaneGeometry.buildPoint(frame, beachCorridor.alongMin + 120, beachCorridor.lateralM)

      assert.are.same(beachCorridor.cells[3], LaneGeometry.findMineCell(frame, corridors, pos))
      assert.is_nil(LaneGeometry.findMineCell(frame, corridors,
        LaneGeometry.buildPoint(frame, beachCorridor.alongMin + 120, beachCorridor.lateralM + 40)))
    end)

    it("should find the cell containing a position on the lane center line", function()
      local lanes = buildLanes(1)
      local corridors = LaneGeometry.buildMineCorridors(lanes, 50)
      local pos = LaneGeometry.buildPoint(frame, -12 * 1852 + 120, 0)

      local cell = LaneGeometry.findMineCell(frame, corridors, pos)

      assert.are.same(corridors[1].cells[3], cell)
    end)

    it("should return nil for positions outside every lane", function()
      local corridors = LaneGeometry.buildMineCorridors(buildLanes(1), 50)

      assert.is_nil(LaneGeometry.findMineCell(frame, corridors, LaneGeometry.buildPoint(frame, -5000, 100)))
      assert.is_nil(LaneGeometry.findMineCell(frame, corridors, LaneGeometry.buildPoint(frame, -13 * 1852, 0)))
    end)

    -- The cell edge is inclusive and the last cell takes the shore end
    it("should accept the lane end and the half width edge", function()
      local lanes = buildLanes(1)
      local corridors = LaneGeometry.buildMineCorridors(lanes, 50)

      assert.is_not_nil(LaneGeometry.findMineCell(frame, corridors, lanes.waterLanes[1].assaultPoint))
      assert.is_not_nil(LaneGeometry.findMineCell(frame, corridors, LaneGeometry.buildPoint(frame, -5000, 24.9)))
    end)
  end)

  describe("buildWaterLaneLaterals", function()
    it("should put lanes at the midpoints of the ship gaps", function()
      local laterals = LaneGeometry.buildWaterLaneLaterals({ 750, -750, 0 }, 2, buildRouteConfig())

      assert.are.same({ -375, 375 }, laterals)
    end)

    it("should choose the run of gaps nearest the lane center", function()
      local laterals = LaneGeometry.buildWaterLaneLaterals({ -1500, -750, 0, 750, 1500, 2250 }, 2, buildRouteConfig())

      assert.are.same({ -375, 375 }, laterals)
    end)

    it("should return nil when the gaps are too narrow", function()
      assert.is_nil(LaneGeometry.buildWaterLaneLaterals({ -100, 100 }, 1, buildRouteConfig()))
    end)

    it("should return nil when neighboring lanes would exceed the maximum spacing", function()
      assert.is_nil(LaneGeometry.buildWaterLaneLaterals({ -1000, 0, 1500 }, 2, buildRouteConfig()))
    end)

    it("should accept a gap exactly at the minimum width", function()
      assert.are.same({ 250 }, LaneGeometry.buildWaterLaneLaterals({ 0, 500 }, 1, buildRouteConfig()))
    end)

    it("should return nil when there are fewer gaps than lanes", function()
      assert.is_nil(LaneGeometry.buildWaterLaneLaterals({ 0, 750 }, 2, buildRouteConfig()))
    end)
  end)

  describe("buildLanes", function()
    it("should build 4 water lanes and 16 beach lanes for 4 sweepers", function()
      local lanes = buildLanes(4)
      local beachCount = 0
      for _, waterLane in ipairs(lanes.waterLanes) do
        beachCount = beachCount + #waterLane.beachLanes
      end

      assert.are.equal(4, #lanes.waterLanes)
      assert.are.equal(16, beachCount)
    end)

    it("should build 1 water lane with 4 beach lanes on the center line for 1 sweeper", function()
      local lanes = buildLanes(1)
      local _, lateral = project(lanes.waterLanes[1].launchPoint)

      assert.are.equal(1, #lanes.waterLanes)
      assert.are.equal(4, #lanes.waterLanes[1].beachLanes)
      assert.is_near(0, lateral, 0.01)
    end)

    it("should place water lanes at the given laterals", function()
      local lanes = LaneGeometry.buildLanes({
        origin = ORIGIN, bearing = BEARING, count = 2, laterals = { -300, 420 },
        inlandDepthM = 400, exitDepthM = 700, rallyDepthM = 1700, areaMarginM = 60, routeConfig = buildRouteConfig(),
      })
      local _, left = project(lanes.waterLanes[1].launchPoint)
      local _, right = project(lanes.waterLanes[2].launchPoint)

      assert.is_near(-300, left, 0.01)
      assert.is_near(420, right, 0.01)
    end)

    it("should space water lanes 750 m apart symmetric about the lane center", function()
      local lanes = buildLanes(4)
      local laterals = {}
      for _, waterLane in ipairs(lanes.waterLanes) do
        local _, lateral = project(waterLane.launchPoint)
        table.insert(laterals, lateral)
      end

      assert.is_near(-1125, laterals[1], 0.01)
      assert.is_near(-375, laterals[2], 0.01)
      assert.is_near(375, laterals[3], 0.01)
      assert.is_near(1125, laterals[4], 0.01)
    end)

    -- Inner beach lanes are 120 m apart, outer ones 120 m further
    it("should offset beach lanes -180/-60/+60/+180 m from their water lane", function()
      local waterLane = buildLanes(1).waterLanes[1]
      local expected = { -180, -60, 60, 180 }

      for j, beachLane in ipairs(waterLane.beachLanes) do
        local _, lateral = project(beachLane.assaultPoint)
        assert.is_near(expected[j], lateral, 0.01)
      end
    end)

    it("should place deploy, launch, assault, shore and end points on their lines", function()
      local waterLane = buildLanes(1).waterLanes[1]
      local beachLane = waterLane.beachLanes[1]

      assert.is_near(-12 * 1852, (project(waterLane.deployPoint)), 0.01)
      assert.is_near(-3 * 1852, (project(waterLane.launchPoint)), 0.01)
      assert.is_near(-2 * 1852, (project(waterLane.assaultPoint)), 0.01)
      assert.is_near(-100, (project(beachLane.shorePoint)), 0.01)
      assert.is_near(400, (project(beachLane.endPoint)), 0.01)
      assert.is_near(700, (project(beachLane.exitPoint)), 0.01)
      assert.is_near(1700, (project(beachLane.rallyPoint)), 0.01)
      assert.are.equal("W1-B1", beachLane.id)
      assert.are.equal(constants.BEACH_LANE_PHASES.BLOCKED, beachLane.phase)
    end)

    it("should build the sweep course as water lane then A-S-S-A-A-S-S-A serpentine", function()
      local waterLane = buildLanes(1).waterLanes[1]
      local beachLanes = waterLane.beachLanes
      local expected = {
        waterLane.deployPoint, waterLane.launchPoint, waterLane.assaultPoint,
        beachLanes[1].assaultPoint, beachLanes[1].shorePoint, beachLanes[2].shorePoint, beachLanes[2].assaultPoint,
        beachLanes[3].assaultPoint, beachLanes[3].shorePoint, beachLanes[4].shorePoint, beachLanes[4].assaultPoint,
      }

      assert.are.same(expected, waterLane.sweepCourse)
    end)

    it("should build a 4-corner sweep mission area around the beach lanes", function()
      local area = buildLanes(1).waterLanes[1].missionArea
      local along1, lateral1 = project(area[1])
      local along3, lateral3 = project(area[3])
      local along2, lateral2 = project(area[2])
      local along4, lateral4 = project(area[4])

      assert.are.equal(4, #area)
      assert.is_near(-12 * 1852, along2, 0.01)
      assert.is_near(240, lateral2, 0.01)
      assert.is_near(-100, along4, 0.01)
      assert.is_near(-240, lateral4, 0.01)
      assert.is_near(-12 * 1852, along1, 0.01)
      assert.is_near(-240, lateral1, 0.01)
      assert.is_near(-100, along3, 0.01)
      assert.is_near(240, lateral3, 0.01)
    end)
  end)

  describe("calculateDepthRangeM", function()
    it("should return the shallowest and deepest polygon vertices along the bearing", function()
      local polygon = {
        LaneGeometry.buildPoint(frame, 50, -500),
        LaneGeometry.buildPoint(frame, 320, -500),
        LaneGeometry.buildPoint(frame, 250, 500),
      }

      local nearM, farM = LaneGeometry.calculateDepthRangeM(frame, polygon)
      assert.is_near(50, nearM, 0.01)
      assert.is_near(320, farM, 0.01)
    end)
  end)

  describe("calculateCrossingM", function()
    ---Rectangle `widthM` x `depthM` centered `centerM` inland, turned `rotationDeg` clockwise off the bearing
    local function buildRectangle(centerM, widthM, depthM, rotationDeg)
      local theta = math.rad(rotationDeg)
      local corners = {}
      for _, local_ in ipairs({ { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }) do
        local l, a = local_[1] * widthM / 2, local_[2] * depthM / 2
        local along = centerM + a * math.cos(theta) - l * math.sin(theta)
        local lateral = a * math.sin(theta) + l * math.cos(theta)
        table.insert(corners, LaneGeometry.buildPoint(frame, along, lateral))
      end
      return corners
    end

    it("should equal the depth of an area squared to the bearing", function()
      assert.is_near(120, LaneGeometry.calculateCrossingM(frame, buildRectangle(300, 4000, 120, 0)), 0.5)
    end)

    it("should be the slanted path through a turned strip, not the whole span it covers", function()
      local strip = buildRectangle(300, 4000, 120, 30)

      -- 120 / cos(30) = 138.6, while its span along the bearing is over 2 km
      assert.is_near(138.6, LaneGeometry.calculateCrossingM(frame, strip), 0.5)
      local nearM, farM = LaneGeometry.calculateDepthRangeM(frame, strip)
      assert.is_true(farM - nearM > 2000)
    end)

    it("should be 0 without an area", function()
      assert.are.equal(0, LaneGeometry.calculateCrossingM(frame, {}))
    end)
  end)

  describe("isSegmentIntersecting", function()
    ---@param x number
    ---@param y number
    local function p(x, y) return { longitude = x, latitude = y } end

    it("should detect crossing segments", function()
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(0, 0), p(2, 2), p(0, 2), p(2, 0)))
    end)

    it("should count an endpoint touching the other segment", function()
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(0, 0), p(1, 1), p(1, 1), p(2, 0)))
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(0, 0), p(2, 0), p(1, 0), p(1, 5)))
    end)

    it("should count collinear overlapping segments", function()
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(0, 0), p(2, 0), p(1, 0), p(3, 0)))
    end)

    it("should count an endpoint of either segment touching the other, whichever segment it is", function()
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(1, 0), p(1, 5), p(0, 0), p(2, 0)))
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(1, 5), p(1, 0), p(0, 0), p(2, 0)))
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(0, 0), p(2, 0), p(1, 5), p(1, 0)))
    end)

    it("should detect crossing segments of fine-grained coordinates", function()
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(0, 0), p(0.001, 0.001), p(0, 0.001), p(0.001, 0)))
      assert.is_false(LaneGeometry.isSegmentIntersecting(p(0, 0), p(0.001, 0), p(0, 0.001), p(0.001, 0.001)))
    end)

    it("should detect crossing segments in either direction", function()
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(2, 2), p(0, 0), p(2, 0), p(0, 2)))
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(0, 0), p(2, 2), p(2, 0), p(0, 2)))
      assert.is_true(LaneGeometry.isSegmentIntersecting(p(2, 0), p(0, 2), p(0, 0), p(2, 2)))
    end)

    it("should not report segments whose lines cross outside one of them", function()
      assert.is_false(LaneGeometry.isSegmentIntersecting(p(0, 0), p(10, 0), p(1, 1), p(1, 3)))
      assert.is_false(LaneGeometry.isSegmentIntersecting(p(1, 1), p(1, 3), p(0, 0), p(10, 0)))
    end)

    it("should not report vertical collinear segments that do not overlap", function()
      assert.is_false(LaneGeometry.isSegmentIntersecting(p(0, 0), p(0, 1), p(0, 2), p(0, 3)))
    end)

    it("should not report parallel or separated segments", function()
      assert.is_false(LaneGeometry.isSegmentIntersecting(p(0, 0), p(2, 0), p(0, 1), p(2, 1)))
      assert.is_false(LaneGeometry.isSegmentIntersecting(p(0, 0), p(1, 0), p(2, 0), p(3, 0)))
      assert.is_false(LaneGeometry.isSegmentIntersecting(p(0, 0), p(1, 1), p(2, 0), p(3, -5)))
    end)
  end)

  describe("buildObstacleCells", function()
    local polygon = {
      LaneGeometry.buildPoint(frame, 0, 0),
      LaneGeometry.buildPoint(frame, 0, 100),
      LaneGeometry.buildPoint(frame, 200, 100),
      LaneGeometry.buildPoint(frame, 200, 0),
    }

    -- A 200 x 100 m rectangle is tiled by 8 cells of 50 m
    it("should tile the polygon with intact 50 m cells", function()
      local cells = LaneGeometry.buildObstacleCells(frame, polygon, 50)

      assert.are.equal(8, #cells)
      for _, cell in ipairs(cells) do
        assert.are.equal(4, #cell.corners)
        assert.are.equal(constants.OBSTACLE_CELL_STATES.INTACT, cell.state)
      end
    end)

    it("should tile each cell as a 50 m square on the lane grid", function()
      local cells = LaneGeometry.buildObstacleCells(frame, polygon, 50)

      local minAlong, maxAlong, minLateral, maxLateral = math.huge, -math.huge, math.huge, -math.huge
      for _, cell in ipairs(cells) do
        local cellMinAlong, cellMaxAlong, cellMinLateral, cellMaxLateral = measureExtent(cell.corners)
        assert.is_near(50, cellMaxAlong - cellMinAlong, 0.01)
        assert.is_near(50, cellMaxLateral - cellMinLateral, 0.01)
        minAlong, maxAlong = math.min(minAlong, cellMinAlong), math.max(maxAlong, cellMaxAlong)
        minLateral, maxLateral = math.min(minLateral, cellMinLateral), math.max(maxLateral, cellMaxLateral)
      end
      assert.is_near(0, minAlong, 0.01)
      assert.is_near(200, maxAlong, 0.01)
      assert.is_near(0, minLateral, 0.01)
      assert.is_near(100, maxLateral, 0.01)
    end)

    it("should keep only the grid cells whose center is inside a polygon that is off the grid", function()
      local offGrid = {
        LaneGeometry.buildPoint(frame, 30, 10),
        LaneGeometry.buildPoint(frame, 30, 60),
        LaneGeometry.buildPoint(frame, 130, 60),
        LaneGeometry.buildPoint(frame, 130, 10),
      }

      local cells = LaneGeometry.buildObstacleCells(frame, offGrid, 50)

      -- centers at along 75 and 125 and lateral 25 are inside; along 25 and lateral 75 are outside
      assert.are.equal(2, #cells)
      local minAlong, maxAlong = measureExtent(cells[1].corners)
      assert.is_near(50, minAlong, 0.01)
      assert.is_near(100, maxAlong, 0.01)
    end)

    it("should keep a cell whose center is inside while its far corner is outside the polygon", function()
      -- A 60 x 60 m square: the 50 m cell at 0..50 has its center inside, the 50..100 cell has its center at 75, outside
      local square = {
        LaneGeometry.buildPoint(frame, 0, 0),
        LaneGeometry.buildPoint(frame, 0, 60),
        LaneGeometry.buildPoint(frame, 60, 60),
        LaneGeometry.buildPoint(frame, 60, 0),
      }

      local cells = LaneGeometry.buildObstacleCells(frame, square, 50)

      assert.are.equal(1, #cells)
    end)

    it("should tile a triangle, the smallest polygon", function()
      local triangle = { polygon[1], polygon[2], polygon[3] }

      assert.is_true(#LaneGeometry.buildObstacleCells(frame, triangle, 50) > 0)
    end)

    it("should count a segment that crosses only the first edge of a cell as touching it", function()
      local cell = LaneGeometry.buildObstacleCells(frame, polygon, 50)[1]
      local from = LaneGeometry.buildPoint(frame, -100, 25)
      local to = LaneGeometry.buildPoint(frame, 25, 25)

      assert.is_true(LaneGeometry.isSegmentTouchingCell(from, to, cell))
    end)

    it("should return no cells for fewer than 3 points", function()
      assert.are.same({}, LaneGeometry.buildObstacleCells(frame, { polygon[1], polygon[2] }, 50))
    end)

    it("should block a route through intact cells and allow it once they are cleared", function()
      local cells = LaneGeometry.buildObstacleCells(frame, polygon, 50)
      local route = { LaneGeometry.buildPoint(frame, -100, 60), LaneGeometry.buildPoint(frame, 300, 60) }

      assert.is_false(LaneGeometry.isRouteClear(route, cells))

      for _, cell in ipairs(cells) do
        if LaneGeometry.isSegmentTouchingCell(route[1], route[2], cell) then
          cell.state = constants.OBSTACLE_CELL_STATES.CLEARED
        end
      end

      assert.is_true(LaneGeometry.isRouteClear(route, cells))
    end)

    it("should allow a route that never touches a cell", function()
      local cells = LaneGeometry.buildObstacleCells(frame, polygon, 50)
      local route = { LaneGeometry.buildPoint(frame, -100, 300), LaneGeometry.buildPoint(frame, 300, 300) }

      assert.is_true(LaneGeometry.isRouteClear(route, cells))
    end)
  end)

  describe("offsetPath", function()
    local FRAME = { origin = ORIGIN, bearing = 0 }

    it("should keep lateralM to the right of a straight path", function()
      local path = { LaneGeometry.buildPoint(FRAME, 0, 0), LaneGeometry.buildPoint(FRAME, 2000, 0) }

      local shifted = LaneGeometry.offsetPath(path, 100)

      for i, point in ipairs(shifted) do
        local along, lateral = LaneGeometry.projectPoint(FRAME, point)
        assert.is_near((i - 1) * 2000, along, 0.5)
        assert.is_near(100, lateral, 0.5)
      end
    end)

    it("should shift to the left for a negative lateralM", function()
      local path = { LaneGeometry.buildPoint(FRAME, 0, 0), LaneGeometry.buildPoint(FRAME, 2000, 0) }

      local _, lateral = LaneGeometry.projectPoint(FRAME, LaneGeometry.offsetPath(path, -100)[2])

      assert.is_near(-100, lateral, 0.5)
    end)

    it("should keep the distance on both legs of a right-angle turn", function()
      local path = {
        LaneGeometry.buildPoint(FRAME, 0, 0),
        LaneGeometry.buildPoint(FRAME, 1000, 0),
        LaneGeometry.buildPoint(FRAME, 1000, 1000),
      }

      local shifted = LaneGeometry.offsetPath(path, 100)

      local along, lateral = LaneGeometry.projectPoint(FRAME, shifted[2])
      assert.is_near(900, along, 0.5)
      assert.is_near(100, lateral, 0.5)
      along, lateral = LaneGeometry.projectPoint(FRAME, shifted[3])
      assert.is_near(900, along, 0.5)
      assert.is_near(1000, lateral, 0.5)
    end)

    it("should cap how far a sharp turn throws a vertex", function()
      local path = {
        LaneGeometry.buildPoint(FRAME, 0, 0),
        LaneGeometry.buildPoint(FRAME, 1000, 0),
        LaneGeometry.buildPoint(FRAME, 0, 10),
      }

      local shifted = LaneGeometry.offsetPath(path, 100)

      assert.is_true(LaneGeometry.calculateDistanceM(path[2], shifted[2]) <= 200.5)
    end)
  end)
end)
