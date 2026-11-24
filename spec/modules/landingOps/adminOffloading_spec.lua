---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- LandingOps AdminOffloading Unit Tests
local AdminOffloading = require("src.modules.landingOps.adminOffloading.init")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local Utils = require("src.utils.utils")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("AdminOffloading", function()
  autoRevert(before_each, after_each)

  local LANE_PHASES = constants.BEACH_LANE_PHASES
  local ORIGIN = { latitude = 25.0, longitude = 121.0 }
  local BEARING = 150
  local frame = { origin = ORIGIN, bearing = BEARING }
  local ARRIVAL_NM = 0.15
  local LST_SPEED = 8

  ---@type table<string, table>
  local units
  local addUnitStub
  local addedUnits
  local clock

  ---@param beachLaneOffsetsM number[]
  ---@return table
  local function buildRouteConfig(beachLaneOffsetsM)
    return {
      deployLineNm = 12, launchLineNm = 3, assaultLineNm = 2,
      waterLaneSpacingM = 750, beachLaneOffsetsM = beachLaneOffsetsM or { -180, -60, 60, 180 }, shoreStandoffM = 100,
      columnSpacingM = 100, queueDepth = 5, queueSpacingM = 50, laneTieNm = 0.5, laneTieM = 100, arrivalNm = 0.1,
    }
  end

  ---@param waterLaneCount integer
  ---@param beachLaneOffsetsM? number[]
  ---@return table
  local function buildClosedAmphibOps(waterLaneCount, beachLaneOffsetsM)
    local routeConfig = buildRouteConfig(beachLaneOffsetsM)
    return {
      route = routeConfig,
      formation = { brake = { distanceNm = 0.5, speedKt = 5 } },
      adminOffloading = {
        roroBatchSize = 20, bargeStandoffM = 500, bridgeStandoffM = 250, roroQueueSpacingM = 300,
        shipArrivalNm = ARRIVAL_NM,
      },
      lanes = LaneGeometry.buildLanes({
        origin = ORIGIN, bearing = BEARING, count = waterLaneCount,
        inlandDepthM = 400, exitDepthM = 700, rallyDepthM = 1700,
        areaMarginM = 60, routeConfig = routeConfig,
      }),
    }
  end

  local zone = {
    name = "Sishu",
    movement = { holdingAreas = { deployLine = { "RP-LST" } } },
    landing = { lst = { speed = LST_SPEED } },
  }

  ---@param amphibOps table
  ---@return table
  local function buildZoneState(amphibOps)
    return ZoneStateFixture({ lanes = amphibOps.lanes })
  end

  ---@param amphibOps table
  ---@param waterLaneIndex integer
  ---@param beachLaneIndex integer
  ---@return table
  local function beachLane(amphibOps, waterLaneIndex, beachLaneIndex)
    return amphibOps.lanes.waterLanes[waterLaneIndex].beachLanes[beachLaneIndex]
  end

  ---@param amphibOps table
  ---@param lanePhases string[]|nil Stage per beach lane of every water lane; nil opens every lane
  local function openLanes(amphibOps, lanePhases)
    for _, waterLane in ipairs(amphibOps.lanes.waterLanes) do
      for j, lane in ipairs(waterLane.beachLanes) do
        lane.phase = lanePhases and lanePhases[j] or LANE_PHASES.OPEN
      end
    end
  end

  ---@param waterLaneCount integer
  ---@param beachLaneOffsetsM? number[]
  ---@return table # Amphib ops config with every beach lane open
  local function buildAmphibOps(waterLaneCount, beachLaneOffsetsM)
    local amphibOps = buildClosedAmphibOps(waterLaneCount, beachLaneOffsetsM)
    openLanes(amphibOps)
    return amphibOps
  end

  ---@param point table
  ---@return number alongM
  ---@return number lateralM
  local function project(point)
    return LaneGeometry.projectPoint(frame, point)
  end

  ---@param guid string
  ---@param name string
  ---@param cargoCount integer
  ---@return table
  local function addShip(guid, name, cargoCount)
    local cargo = {}
    for i = 1, cargoCount do
      table.insert(cargo, { guid = guid .. "-C" .. i, dbid = 3000 + i, name = "Veh-" .. guid .. "-" .. i, Type = 1 })
    end
    local pos = LaneGeometry.buildPoint(frame, -22000, 0)
    local unit = {
      guid = guid, name = name, type = "Ship", latitude = pos.latitude, longitude = pos.longitude,
      course = {}, manualSpeed = 10, holdposition = false,
      inDeployLine = true,
      cargo = { [1] = { cargo = cargo } },
      rtbCount = 0,
    }
    unit.inArea = function(self) return self.inDeployLine end
    unit.deleteUnitCargo = function(self, cargoGuid)
      for i, item in ipairs(self.cargo[1].cargo) do
        if item.guid == cargoGuid then table.remove(self.cargo[1].cargo, i) end
      end
    end
    unit.RTB = function(self) self.rtbCount = self.rtbCount + 1 end
    units[guid] = unit
    return unit
  end

  ---@param unit table
  ---@param point table
  local function placeAt(unit, point)
    unit.latitude, unit.longitude = point.latitude, point.longitude
  end

  ---@return table[]
  local function buildShips()
    local ships = {}
    for guid in pairs(units) do table.insert(ships, { guid = guid }) end
    table.sort(ships, function(a, b) return a.guid < b.guid end)
    return ships
  end

  ---@param amphibOps table
  ---@param zoneState table
  ---@return boolean
  local function tick(amphibOps, zoneState)
    return AdminOffloading.update(amphibOps, zone, zoneState, { ships = buildShips(), currentTime = clock })
  end

  ---@param zoneState table
  ---@param index? integer
  ---@return table
  local function group(zoneState, index)
    return zoneState.adminOffloading.groups[index or 1]
  end

  ---@param zoneState table
  ---@return integer[] # Vehicles sent to each rally lane of group 1, in rally order
  local function sentCounts(zoneState)
    local counts = {}
    for _, rallyLane in ipairs(group(zoneState).rallyLanes) do
      table.insert(counts, rallyLane.sentCount)
    end
    return counts
  end

  ---Park the barge of group 1 at its park point and tick so the bridge is built
  ---@param amphibOps table
  ---@param zoneState table
  local function parkBarge(amphibOps, zoneState)
    local g = group(zoneState)
    local lane = beachLane(amphibOps, 1, tonumber(g.bargeLaneId:match("B(%d+)$")))
    local _, lateral = project(lane.shorePoint)
    placeAt(units[g.bargeGuid], LaneGeometry.buildPoint(frame, -500, lateral))
    tick(amphibOps, zoneState)
  end

  before_each(function()
    units = {}
    addedUnits = {}
    clock = 1000
    stub(Logger, "log")
    stub(Logger, "warn")
    stub(Logger, "error")
    stub(GameApi, "ScenEdit_GetUnit", function(guid) return units[guid] end)
    stub(GameApi, "Tool_Range", function(a, b)
      local from = type(a) == "string" and units[a] or a
      local to = type(b) == "string" and units[b] or b
      return LaneGeometry.calculateDistanceM(from, to) / constants.METERS_PER_NM
    end)
    addUnitStub = stub(GameApi, "ScenEdit_AddUnit", function(params)
      local unit = { guid = "NEW-" .. (#addedUnits + 1), params = params }
      table.insert(addedUnits, unit)
      units[unit.guid] = unit
      return unit
    end)
  end)

  ---@return table[] # Added units that are not the bridge
  local function findVehicles()
    local vehicles = {}
    for _, unit in ipairs(addedUnits) do
      if unit.params.dbid ~= constants.PLATFORMS.BRIDGE then table.insert(vehicles, unit) end
    end
    return vehicles
  end

  describe("barge groups", function()
    it("should put the barge on the middle lane of the window nearest the water lane center", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)

      tick(amphibOps, zoneState)

      local g = group(zoneState)
      assert.are.equal("W1", g.waterLaneId)
      assert.are.equal("W1-B2", g.bargeLaneId)
      assert.are.same({ "W1-B1", "W1-B3" }, { g.berths[1].beachLaneId, g.berths[2].beachLaneId })
    end)

    it("should choose the window closest to the water lane center over the first open one", function()
      local amphibOps = buildAmphibOps(1, { -300, -180, -60, 60, 180, 300 })
      openLanes(amphibOps, { "open", "open", "open", "open", "open", "blocked" })
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)

      tick(amphibOps, zoneState)

      assert.are.equal("W1-B3", group(zoneState).bargeLaneId)
    end)

    it("should break a tie toward the lower index", function()
      local amphibOps = buildAmphibOps(1, { -300, -180, -60, 60, 180, 300 })
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)

      tick(amphibOps, zoneState)

      assert.are.equal("W1-B3", group(zoneState).bargeLaneId)
      assert.are.equal("W1-B2", group(zoneState).berths[1].beachLaneId)
    end)

    it("should skip a window with a lane that is not open", function()
      local amphibOps = buildAmphibOps(1)
      openLanes(amphibOps, { "blocked", "open", "open", "open" })
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)

      tick(amphibOps, zoneState)

      assert.are.equal("W1-B3", group(zoneState).bargeLaneId)
    end)

    it("should form no group while no window of three lanes is open", function()
      local amphibOps = buildAmphibOps(1)
      openLanes(amphibOps, { "open", "sealed", "open", "open" })
      local zoneState = buildZoneState(amphibOps)
      local barge = addShip("BARGE-1", "Barge", 0)

      tick(amphibOps, zoneState)

      assert.are.same({}, zoneState.adminOffloading.groups)
      assert.are.same({}, barge.course)
    end)

    it("should form one group per water lane at most", function()
      local amphibOps = buildAmphibOps(2)
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)
      addShip("BARGE-2", "Barge", 0)
      addShip("BARGE-3", "Barge", 0)

      tick(amphibOps, zoneState)

      assert.are.equal(2, #zoneState.adminOffloading.groups)
      assert.are.equal("W1", group(zoneState, 1).waterLaneId)
      assert.are.equal("W2", group(zoneState, 2).waterLaneId)
      assert.is_nil(units["BARGE-3"].course[1])
    end)

    it("should ignore a barge outside the deploy line", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0).inDeployLine = false

      tick(amphibOps, zoneState)

      assert.are.equal(0, #zoneState.adminOffloading.groups)
    end)

    it("should sail the barge through the swept water lane and park it 500 m off the lane center", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      local barge = addShip("BARGE-1", "Barge", 0)

      tick(amphibOps, zoneState)

      local waterLane = amphibOps.lanes.waterLanes[1]
      local lane = beachLane(amphibOps, 1, 2)
      local course = barge.course
      assert.are.same({ waterLane.deployPoint, waterLane.launchPoint, waterLane.assaultPoint, lane.assaultPoint },
        { course[1], course[2], course[3], course[4] })
      local along, lateral = project(course[#course])
      local _, laneLateral = project(lane.shorePoint)
      assert.is.near(-500, along, 0.5)
      assert.is.near(laneLateral, lateral, 0.5)
      assert.are.equal(LST_SPEED, barge.manualSpeed)
    end)

    it("should hold the barge on arrival and build the bridge 250 m off the lane center once", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      local barge = addShip("BARGE-1", "Barge", 0)
      tick(amphibOps, zoneState)
      assert.are.equal(0, #addedUnits)

      parkBarge(amphibOps, zoneState)
      tick(amphibOps, zoneState)

      assert.is_true(barge.holdposition)
      assert.are.equal(0, barge.manualSpeed)
      assert.are.equal(constants.OFFLOAD_GROUP_PHASES.BRIDGED, group(zoneState).phase)
      assert.are.equal(1, #addedUnits)
      local bridge = addedUnits[1].params
      assert.are.equal(constants.PLATFORMS.BRIDGE, bridge.dbid)
      local along, lateral = project(bridge)
      local _, laneLateral = project(beachLane(amphibOps, 1, 2).shorePoint)
      assert.is.near(-250, along, 0.5)
      assert.is.near(laneLateral, lateral, 0.5)
      assert.are.equal(addedUnits[1].guid, group(zoneState).bridgeGuid)
    end)

    it("should count the barge as parked once it reaches the point it was sent to", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      local barge = addShip("BARGE-1", "Barge", 0)
      tick(amphibOps, zoneState)

      placeAt(barge, barge.course[#barge.course])
      tick(amphibOps, zoneState)

      assert.is_true(barge.holdposition)
      assert.are.equal(constants.OFFLOAD_GROUP_PHASES.BRIDGED, group(zoneState).phase)
    end)

    it("should not hold a barge that is still en route", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      local barge = addShip("BARGE-1", "Barge", 0)

      tick(amphibOps, zoneState)
      tick(amphibOps, zoneState)

      assert.is_false(barge.holdposition)
      assert.are.equal(constants.OFFLOAD_GROUP_PHASES.SAILING, group(zoneState).phase)
    end)

    it("should retry the bridge on the next tick when it cannot be built", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)
      tick(amphibOps, zoneState)
      addUnitStub:revert()
      stub(GameApi, "ScenEdit_AddUnit").returns(nil)

      parkBarge(amphibOps, zoneState)

      assert.is_nil(group(zoneState).bridgeGuid)
      assert.are.equal(constants.OFFLOAD_GROUP_PHASES.PARKED, group(zoneState).phase)
    end)
  end)

  describe("RORO queues", function()
    ---@return table amphibOps
    ---@return table zoneState
    local function setUpGroup()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)
      tick(amphibOps, zoneState)
      return amphibOps, zoneState
    end

    it("should send ROROs to the shorter queue, ties to the first group then the left berth", function()
      local amphibOps, zoneState = setUpGroup()
      addShip("RORO-1", "RORO", 2)
      addShip("RORO-2", "RORO", 2)
      addShip("RORO-3", "RORO", 2)

      tick(amphibOps, zoneState)

      local g = group(zoneState)
      assert.are.same({ "RORO-1", "RORO-3" }, g.berths[1].queue)
      assert.are.same({ "RORO-2" }, g.berths[2].queue)
    end)

    it("should spread ROROs over the groups of every water lane", function()
      local amphibOps = buildAmphibOps(2)
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)
      addShip("BARGE-2", "Barge", 0)
      for i = 1, 5 do addShip("RORO-" .. i, "RORO", 1) end

      tick(amphibOps, zoneState)

      local queues = {}
      for _, g in ipairs(zoneState.adminOffloading.groups) do
        for _, berth in ipairs(g.berths) do table.insert(queues, #berth.queue) end
      end
      assert.are.same({ 2, 1, 1, 1 }, queues)
    end)

    it("should route a RORO through the swept lane and park it at its queue slot", function()
      local amphibOps, zoneState = setUpGroup()
      addShip("RORO-1", "RORO", 2)
      addShip("RORO-2", "RORO", 2)
      addShip("RORO-3", "RORO", 2)

      tick(amphibOps, zoneState)

      local waterLane = amphibOps.lanes.waterLanes[1]
      local roro3 = units["RORO-3"]
      local lane = beachLane(amphibOps, 1, 1)
      assert.are.same({ waterLane.deployPoint, waterLane.launchPoint, waterLane.assaultPoint, lane.assaultPoint },
        { roro3.course[1], roro3.course[2], roro3.course[3], roro3.course[4] })
      local along, lateral = project(roro3.course[#roro3.course])
      local _, laneLateral = project(lane.shorePoint)
      assert.is.near(-800, along, 0.5)
      assert.is.near(laneLateral, lateral, 0.5)
      local frontAlong = project(units["RORO-1"].course[#units["RORO-1"].course])
      assert.is.near(-500, frontAlong, 0.5)
      assert.are.equal(LST_SPEED, roro3.manualSpeed)
    end)

    it("should never assign a RORO with empty cargo or one outside the deploy line", function()
      local amphibOps, zoneState = setUpGroup()
      addShip("RORO-EMPTY", "RORO", 0)
      addShip("RORO-FAR", "RORO", 2).inDeployLine = false

      tick(amphibOps, zoneState)

      assert.are.same({}, group(zoneState).berths[1].queue)
      assert.are.same({}, group(zoneState).berths[2].queue)
    end)

    it("should assign no RORO while there is no group", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      local roro = addShip("RORO-1", "RORO", 2)

      tick(amphibOps, zoneState)

      assert.are.same({}, roro.course)
    end)

    it("should hold a RORO that reaches its slot and stamp the front RORO parked with the sim time", function()
      local amphibOps, zoneState = setUpGroup()
      local roro = addShip("RORO-1", "RORO", 2)
      tick(amphibOps, zoneState)
      assert.is_nil(group(zoneState).berths[1].parkedAt)

      placeAt(roro, roro.course[#roro.course])
      clock = 1234
      tick(amphibOps, zoneState)
      clock = 1300
      tick(amphibOps, zoneState)

      assert.is_true(roro.holdposition)
      assert.are.equal(1234, group(zoneState).berths[1].parkedAt)
    end)

    describe("when the front RORO is empty", function()
      local amphibOps, zoneState, front, second

      before_each(function()
        amphibOps, zoneState = setUpGroup()
        front = addShip("RORO-1", "RORO", 2)
        addShip("RORO-2", "RORO", 2)
        second = addShip("RORO-3", "RORO", 2)
        tick(amphibOps, zoneState)
        placeAt(front, front.course[#front.course])
        tick(amphibOps, zoneState)
      end)

      it("should recall it and take it off the queue", function()
        front.cargo[1].cargo = {}

        tick(amphibOps, zoneState)

        assert.are.equal(1, front.rtbCount)
        assert.are.same({ "RORO-3" }, group(zoneState).berths[1].queue)
        assert.is_nil(group(zoneState).berths[1].parkedAt)
      end)

      it("should move a RORO still under way up a slot along the lane waypoints still ahead of it", function()
        local before = { table.unpack(second.course, 1, 4) }
        placeAt(second, LaneGeometry.buildPoint(frame, -25000, 0))
        front.cargo[1].cargo = {}

        tick(amphibOps, zoneState)

        assert.are.same(before, { table.unpack(second.course, 1, 4) })
        local along = project(second.course[#second.course])
        assert.is.near(-500, along, 0.5)
      end)

      it("should not send a RORO past the assault line back out to the lane waypoints", function()
        local waterLane = amphibOps.lanes.waterLanes[1]
        local lane = beachLane(amphibOps, 1, 1)
        local _, laneLateral = project(lane.shorePoint)
        placeAt(second, LaneGeometry.buildPoint(frame, -1500, laneLateral))
        front.cargo[1].cargo = {}

        tick(amphibOps, zoneState)

        for _, waypoint in ipairs(second.course) do
          assert.is_true(project(waypoint) > project(waterLane.assaultPoint))
        end
        assert.is.near(-500, (project(second.course[#second.course])), 0.5)
      end)

      it("should clear the hold and set a one-waypoint course for a parked RORO", function()
        placeAt(second, second.course[#second.course])
        tick(amphibOps, zoneState)
        assert.is_true(second.holdposition)
        front.cargo[1].cargo = {}

        tick(amphibOps, zoneState)

        assert.is_false(second.holdposition)
        assert.are.equal(1, #second.course)
        assert.is.near(-500, (project(second.course[1])), 0.5)
        assert.are.equal(amphibOps.formation.brake.speedKt, second.manualSpeed)
      end)

      it("should hold a RORO that moved up a slot at its new slot point, not the old one", function()
        local oldPoint = second.course[#second.course]
        front.cargo[1].cargo = {}
        tick(amphibOps, zoneState)
        local newPoint = second.course[#second.course]

        placeAt(second, oldPoint)
        tick(amphibOps, zoneState)
        assert.is_false(second.holdposition)

        placeAt(second, newPoint)
        tick(amphibOps, zoneState)
        assert.is_true(second.holdposition)
      end)

      it("should not assign the recalled RORO again", function()
        front.cargo[1].cargo = {}
        tick(amphibOps, zoneState)
        tick(amphibOps, zoneState)

        assert.are.equal(1, front.rtbCount)
        assert.are.same({ "RORO-3" }, group(zoneState).berths[1].queue)
      end)
    end)
  end)

  describe("offloading", function()
    local amphibOps, zoneState, roro, parkPoint

    ---@param cargoCount integer
    local function setUpBerth(cargoCount)
      amphibOps = buildAmphibOps(1)
      zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)
      tick(amphibOps, zoneState)
      roro = addShip("RORO-1", "RORO", cargoCount)
      tick(amphibOps, zoneState)
      parkPoint = roro.course[#roro.course]
    end

    local function parkRoro()
      placeAt(roro, parkPoint)
      tick(amphibOps, zoneState)
    end

    it("should not offload before the barge is parked and the bridge stands", function()
      setUpBerth(3)

      parkRoro()
      parkRoro()

      assert.are.equal(0, #findVehicles())
      assert.are.equal(3, #roro.cargo[1].cargo)
    end)

    it("should not offload while the front RORO is not parked", function()
      setUpBerth(3)

      parkBarge(amphibOps, zoneState)
      tick(amphibOps, zoneState)

      assert.are.equal(0, #findVehicles())
    end)

    it("should spawn every vehicle at the barge lane exit point and send it to its own lane rally row", function()
      setUpBerth(3)
      parkBarge(amphibOps, zoneState)

      parkRoro()

      local vehicles = findVehicles()
      local exit = beachLane(amphibOps, 1, 2).exitPoint
      assert.are.equal(3, #vehicles)
      for _, vehicle in ipairs(vehicles) do
        assert.are.equal(exit.latitude, vehicle.params.latitude)
        assert.are.equal(exit.longitude, vehicle.params.longitude)
        assert.are.equal(2, #vehicle.course)
      end
      assert.are.equal(0, #roro.cargo[1].cargo)
    end)

    it("should spread vehicles round-robin over left, barge and right lane rally rows", function()
      setUpBerth(7)
      parkBarge(amphibOps, zoneState)

      parkRoro()

      local expectedLane = { 1, 2, 3, 1, 2, 3, 1 }
      local expectedSlot = { 1, 1, 1, 2, 2, 2, 3 }
      for n, vehicle in ipairs(findVehicles()) do
        local lane = beachLane(amphibOps, 1, expectedLane[n])
        assert.are.equal(lane.exitPoint, vehicle.course[1])
        local rallyAlong, rallyLateral = project(lane.rallyPoint)
        local along, lateral = project(vehicle.course[2])
        assert.is.near(rallyAlong + expectedSlot[n] * amphibOps.route.queueSpacingM, along, 0.5)
        assert.is.near(rallyLateral, lateral, 0.5)
      end
      assert.are.same({ 3, 2, 2 }, sentCounts(zoneState))
    end)

    it("should offload no more than the batch size per tick and continue the rally rows next tick", function()
      setUpBerth(5)
      amphibOps.adminOffloading.roroBatchSize = 2
      parkBarge(amphibOps, zoneState)

      parkRoro()
      assert.are.equal(2, #findVehicles())
      tick(amphibOps, zoneState)
      tick(amphibOps, zoneState)

      local vehicles = findVehicles()
      assert.are.equal(5, #vehicles)
      local seen = {}
      for _, vehicle in ipairs(vehicles) do
        local key = string.format("%.7f/%.7f", vehicle.course[2].latitude, vehicle.course[2].longitude)
        assert.is_nil(seen[key])
        seen[key] = true
      end
      assert.are.same({ 2, 2, 1 }, sentCounts(zoneState))
    end)

    it("should create a Ground unit for cargo type 2 and a Facility otherwise", function()
      setUpBerth(2)
      roro.cargo[1].cargo[1].Type = 2
      parkBarge(amphibOps, zoneState)

      parkRoro()

      local vehicles = findVehicles()
      assert.are.equal("Ground unit", vehicles[1].params.type)
      assert.are.equal("Facility", vehicles[2].params.type)
      assert.are.equal(constants.SIDES.RED, vehicles[1].params.side)
    end)

    it("should keep the cargo and report the failure when a vehicle cannot be created", function()
      setUpBerth(2)
      parkBarge(amphibOps, zoneState)
      addUnitStub:revert()
      stub(GameApi, "ScenEdit_AddUnit").returns(nil)

      parkRoro()

      assert.are.equal(2, #roro.cargo[1].cargo)
      assert.are.same({ 0, 0, 0 }, sentCounts(zoneState))
      assert.stub(Logger.error).was.called()
    end)

    it("should recall the RORO the tick after its last vehicle left", function()
      setUpBerth(2)
      parkBarge(amphibOps, zoneState)
      parkRoro()

      tick(amphibOps, zoneState)

      assert.are.equal(1, roro.rtbCount)
      assert.are.same({}, group(zoneState).berths[1].queue)
    end)

    describe("with a RORO on each berth", function()
      local right

      ---@param leftCargo integer
      ---@param rightCargo integer
      local function setUpTwoBerths(leftCargo, rightCargo)
        setUpBerth(leftCargo)
        right = addShip("RORO-2", "RORO", rightCargo)
        tick(amphibOps, zoneState)
      end

      local function parkBoth()
        placeAt(roro, roro.course[#roro.course])
        placeAt(right, right.course[#right.course])
        tick(amphibOps, zoneState)
      end

      it("should offload only one RORO per tick while both fronts are parked", function()
        setUpTwoBerths(3, 3)
        amphibOps.adminOffloading.roroBatchSize = 2
        parkBoth()
        parkBarge(amphibOps, zoneState)

        assert.are.equal(2, #findVehicles())
        assert.are.equal(1, #roro.cargo[1].cargo)
        assert.are.equal(3, #right.cargo[1].cargo)
      end)

      it("should let the berth that parked first go first", function()
        setUpTwoBerths(2, 2)
        placeAt(right, right.course[#right.course])
        clock = 1000
        tick(amphibOps, zoneState)
        placeAt(roro, roro.course[#roro.course])
        clock = 1100
        tick(amphibOps, zoneState)
        clock = 1200
        parkBarge(amphibOps, zoneState)

        assert.are.equal(0, #right.cargo[1].cargo)
        assert.are.equal(2, #roro.cargo[1].cargo)
        assert.are.equal(2, group(zoneState).activeBerth)
      end)

      it("should give a tie to berth 1", function()
        setUpTwoBerths(2, 2)
        parkBoth()
        parkBarge(amphibOps, zoneState)

        assert.are.equal(0, #roro.cargo[1].cargo)
        assert.are.equal(2, #right.cargo[1].cargo)
        assert.are.equal(1, group(zoneState).activeBerth)
      end)

      it("should keep offloading the active RORO over several ticks until it is empty", function()
        setUpTwoBerths(5, 3)
        amphibOps.adminOffloading.roroBatchSize = 2
        parkBoth()
        parkBarge(amphibOps, zoneState)
        tick(amphibOps, zoneState)
        tick(amphibOps, zoneState)

        assert.are.equal(0, #roro.cargo[1].cargo)
        assert.are.equal(3, #right.cargo[1].cargo)
        assert.are.equal(5, #findVehicles())
      end)

      it("should recall the empty active RORO and start the other berth in the same tick", function()
        setUpTwoBerths(2, 3)
        parkBoth()
        parkBarge(amphibOps, zoneState)
        assert.are.equal(2, #findVehicles())

        tick(amphibOps, zoneState)

        assert.are.equal(1, roro.rtbCount)
        assert.are.same({}, group(zoneState).berths[1].queue)
        assert.are.equal(2, group(zoneState).activeBerth)
        assert.are.equal(0, #right.cargo[1].cargo)
        assert.are.equal(5, #findVehicles())
      end)

      it("should free the deck when the other berth has nothing ready", function()
        setUpTwoBerths(2, 3)
        placeAt(roro, roro.course[#roro.course])
        tick(amphibOps, zoneState)
        parkBarge(amphibOps, zoneState)

        tick(amphibOps, zoneState)

        assert.are.equal(1, roro.rtbCount)
        assert.is_nil(group(zoneState).activeBerth)
        assert.are.equal(3, #right.cargo[1].cargo)
      end)

      it("should recall an empty front RORO of the waiting berth and shift its queue", function()
        setUpTwoBerths(2, 5)
        amphibOps.adminOffloading.roroBatchSize = 2
        addShip("RORO-3", "RORO", 2)
        tick(amphibOps, zoneState)
        placeAt(right, right.course[#right.course])
        clock = 1000
        tick(amphibOps, zoneState)
        placeAt(roro, roro.course[#roro.course])
        clock = 1100
        tick(amphibOps, zoneState)
        parkBarge(amphibOps, zoneState)
        assert.are.equal(2, group(zoneState).activeBerth)
        roro.cargo[1].cargo = {}

        tick(amphibOps, zoneState)

        assert.are.equal(1, roro.rtbCount)
        assert.are.same({ "RORO-3" }, group(zoneState).berths[1].queue)
        assert.are.equal(2, group(zoneState).activeBerth)
        assert.is_nil(group(zoneState).berths[1].parkedAt)
      end)
    end)
  end)

  describe("absolute safety", function()
    local amphibOps, zoneState, barge, front

    before_each(function()
      amphibOps = buildAmphibOps(1)
      zoneState = buildZoneState(amphibOps)
      barge = addShip("BARGE-1", "Barge", 0)
      tick(amphibOps, zoneState)
      front = addShip("RORO-1", "RORO", 5)
      addShip("RORO-2", "RORO", 5)
      addShip("RORO-3", "RORO", 5)
      tick(amphibOps, zoneState)
      parkBarge(amphibOps, zoneState)
      units["BARGE-1"].course = { { latitude = 1, longitude = 1 } }
    end)

    ---@param lostGuid string
    local function expectAbort(lostGuid)
      local isAborted = tick(amphibOps, zoneState)

      assert.is_true(isAborted)
      assert.is_true(zoneState.adminOffloading.isAborted)
      for _, guid in ipairs({ "BARGE-1", "RORO-1", "RORO-2", "RORO-3" }) do
        if guid ~= lostGuid and units[guid] then
          assert.is_true(units[guid].holdposition)
          assert.are.equal(0, units[guid].manualSpeed)
        end
      end
      assert.are.equal(0, #findVehicles())
    end

    it("should abort and hold everything when the barge is lost", function()
      units["BARGE-1"] = nil
      expectAbort("BARGE-1")
    end)

    it("should abort when a queued RORO is lost", function()
      units["RORO-3"] = nil
      expectAbort("RORO-3")
    end)

    it("should abort when the bridge is lost", function()
      units[group(zoneState).bridgeGuid] = nil
      expectAbort(group(zoneState).bridgeGuid)
    end)

    it("should abort before any offload even when the front RORO is parked", function()
      placeAt(front, front.course[#front.course])
      units["RORO-2"] = nil
      expectAbort("RORO-2")
    end)

    it("should stay aborted and do nothing on later ticks", function()
      units["BARGE-1"] = nil
      tick(amphibOps, zoneState)
      units["BARGE-1"] = barge
      addShip("BARGE-2", "Barge", 0)
      local unitCount = #addedUnits

      assert.is_true(tick(amphibOps, zoneState))

      assert.are.equal(1, #zoneState.adminOffloading.groups)
      assert.are.equal(unitCount, #addedUnits)
    end)

    it("should not count a RORO that already went home", function()
      front.cargo[1].cargo = {}
      tick(amphibOps, zoneState)
      assert.are.equal(1, front.rtbCount)

      units["RORO-1"] = nil

      assert.is_false(tick(amphibOps, zoneState))
      assert.is_false(zoneState.adminOffloading.isAborted)
    end)
  end)

  describe("repeated ticks", function()
    it("should converge: later ticks add no group, bridge, queue entry or vehicle", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)
      local roro = addShip("RORO-1", "RORO", 2)
      tick(amphibOps, zoneState)
      parkBarge(amphibOps, zoneState)
      placeAt(roro, roro.course[#roro.course])
      tick(amphibOps, zoneState)
      tick(amphibOps, zoneState)
      local snapshot = Utils.deepCopy(zoneState.adminOffloading)
      local unitCount = #addedUnits

      for _ = 1, 3 do tick(amphibOps, zoneState) end

      assert.are.equal(unitCount, #addedUnits)
      assert.are.equal(1, #zoneState.adminOffloading.groups)
      assert.are.equal(1, roro.rtbCount)
      snapshot.groups[1].berths[1].queue = {}
      snapshot.groups[1].berths[1].parkedAt = nil
      snapshot.groups[1].activeBerth = nil
      assert.are.same(snapshot, zoneState.adminOffloading)
    end)

    it("should resume from a saved and reloaded state", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = buildZoneState(amphibOps)
      addShip("BARGE-1", "Barge", 0)
      local roro = addShip("RORO-1", "RORO", 2)
      tick(amphibOps, zoneState)
      parkBarge(amphibOps, zoneState)
      placeAt(roro, roro.course[#roro.course])
      tick(amphibOps, zoneState)

      zoneState.adminOffloading = Utils.deepCopy(zoneState.adminOffloading)
      tick(amphibOps, zoneState)

      assert.are.equal(1, #zoneState.adminOffloading.groups)
      assert.are.equal(2, #findVehicles())
      assert.are.same({ 1, 1, 0 }, sentCounts(zoneState))
    end)

    it("should return false and form no group when the zone has no lanes", function()
      local amphibOps = buildAmphibOps(1)
      local zoneState = ZoneStateFixture({})

      assert.is_false(tick(amphibOps, zoneState))
      assert.are.same({}, zoneState.adminOffloading.groups)
    end)
  end)

  describe("fast-forward", function()
    it("should teleport the barge and a RORO to their park points and offload the RORO", function()
      local amphibOps = buildAmphibOps(1)
      amphibOps.debug = { enabled = true }
      local zoneState = buildZoneState(amphibOps)
      zoneState.phase = constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING
      stub(GameApi, "ScenEdit_SetUnit", function(params)
        placeAt(units[params.guid], params)
      end)
      addShip("BARGE-1", "Barge", 0)
      addShip("RORO-1", "RORO", 2)

      tick(amphibOps, zoneState)
      tick(amphibOps, zoneState)

      assert.are.equal(2, #findVehicles())
    end)
  end)
end)
