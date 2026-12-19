---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- LandingOps AcvWave Unit Tests
local AcvWave = require("src.modules.landingOps.acvWave")
local GameApi = require("src.utils.gameApi")
local LaneGeometry = require("src.modules.landingOps.laneGeometry")
local Logger = require("src.utils.logger")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local TrackedUnits = require("src.modules.landingOps.trackedUnits")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("AcvWave", function()
  autoRevert(before_each, after_each)

  local ZBD_DBID, ZTD_DBID = constants.PLATFORMS.ZBD05, constants.PLATFORMS.ZTD05
  local STATION = { latitude = 24.9, longitude = 121.0 }
  local DESTINATION = { { latitude = 25.0, longitude = 121.0 } }
  local ARRIVAL_NM = 0.15

  ---Units the game knows, by GUID: ships, spawned ACVs and pre-launched ACVs
  ---@type table<string, table>
  local units
  ---Range from each ship to its launch station, by GUID
  ---@type table<string, number>
  local rangeNm
  local logStub, errorStub, stubGetPoint, stubAddUnit, stubSetDoctrine, stubReserveCourse, stubHasEnterableLane
  local stubHost

  before_each(function()
    units, rangeNm = {}, {}
    logStub = stub(Logger, "log")
    errorStub = stub(Logger, "error")
    stub(Logger, "warn")
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return units[guid] end)
    stub(GameApi, "Tool_Range").invokes(function(guid) return rangeNm[guid] end)
    stubGetPoint = stub(GameApi, "World_GetPointFromBearing").returns({ latitude = 25.1, longitude = 121.1 })
    local spawned = 0
    stubAddUnit = stub(GameApi, "ScenEdit_AddUnit").invokes(function(spec)
      spawned = spawned + 1
      local unit = { guid = "ACV-" .. spawned, name = spec.name, latitude = spec.latitude, longitude = spec.longitude }
      units[unit.guid] = unit
      return unit
    end)
    stubSetDoctrine = stub(GameApi, "ScenEdit_SetDoctrine").returns(true)
    stubHost = stub(GameApi, "ScenEdit_HostUnitToParent").returns(true)
    stubReserveCourse = stub(RoutePlanner, "reserveCourse")
    stubHasEnterableLane = stub(RoutePlanner, "hasEnterableLane").returns(true)
  end)

  ---@param overrides? table
  ---@return table
  local function buildZone(overrides)
    local zone = {
      name = "ZoneAlpha",
      heading = 90,
      movement = { baseGUID = "BASE-001" },
      landing = { acv = { capacity = { zbd05 = 99, ztd05 = 99 }, destination = DESTINATION }, lst = { speed = 14 } },
    }
    for k, v in pairs(overrides or {}) do zone[k] = v end
    return zone
  end

  ---@param capacity table<string, number>
  ---@return table
  local function buildZoneWithCapacity(capacity)
    return buildZone({ landing = { acv = { capacity = capacity, destination = DESTINATION }, lst = { speed = 14 } } })
  end

  ---@param acvWave? table Overrides of the shared ACV wave settings
  ---@param debug? table
  ---@return table
  local function buildAmphibOps(acvWave, debug)
    local waveConfig = { launchBatchSize = 99, lossRatio = 0.5, holdSec = 600, hovercraftWaitSec = 1000, shipArrivalNm = ARRIVAL_NM, spacingNm = 0.5 }
    for k, v in pairs(acvWave or {}) do waveConfig[k] = v end
    return { acvWave = waveConfig, route = {}, debug = debug }
  end

  ---Create a Type 072A carrying the given number of ZBD and ZTD vehicles
  ---@param zbd integer
  ---@param ztd integer
  ---@param overrides? table
  ---@return table ship
  ---@return string[] deleted GUIDs removed from the ship cargo
  local function buildCargoShip(zbd, ztd, overrides)
    local cargo, deleted = {}, {}
    for i = 1, zbd do table.insert(cargo, { guid = "CARGO-ZBD-" .. i, dbid = ZBD_DBID }) end
    for i = 1, ztd do table.insert(cargo, { guid = "CARGO-ZTD-" .. i, dbid = ZTD_DBID }) end
    local ship = {
      guid = "SHIP-001",
      name = "Type 072A",
      dbid = constants.PLATFORMS.TYPE_072A,
      latitude = 25.0,
      longitude = 121.0,
      cargo = { [1] = { cargo = cargo } },
      RTB = function() end,
    }
    ship.deleteUnitCargo = function(_, guid)
      for i, item in ipairs(cargo) do
        if item.guid == guid then
          table.remove(cargo, i)
          break
        end
      end
      table.insert(deleted, guid)
      return true
    end
    for k, v in pairs(overrides or {}) do ship[k] = v end
    return ship, deleted
  end

  ---Record ACVs of a type launched earlier and still alive
  ---@param zoneState table
  ---@param key string
  ---@param count integer
  local function prelaunch(zoneState, key, count)
    zoneState.acvWave.guids[key] = zoneState.acvWave.guids[key] or {}
    for _ = 1, count do
      local guid = "OLD-" .. key .. "-" .. #zoneState.acvWave.guids[key] + 1
      units[guid] = { guid = guid }
      table.insert(zoneState.acvWave.guids[key], guid)
    end
  end

  ---Remove pre-launched ACVs of a type from the game
  ---@param zoneState table
  ---@param key string
  ---@param count integer
  local function kill(zoneState, key, count)
    for i = 1, count do
      units[zoneState.acvWave.guids[key][i]] = nil
    end
  end

  ---@return table
  local function newZoneState()
    return ZoneStateFixture({ phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING })
  end

  ---Run one zone tick. Each ship sits on its launch station unless unstationed lists it or rangeNm moved it
  ---@param params {ships: table[], zone?: table, zoneState?: table, amphibOps?: table, currentTime?: number, unstationed?: table<string, true>}
  ---@return table zoneState
  local function update(params)
    local zoneState = params.zoneState or newZoneState()
    local shipList = {}
    for _, ship in ipairs(params.ships) do
      units[ship.guid] = ship
      if not (params.unstationed or {})[ship.guid] then
        zoneState.launchStations[ship.guid] = STATION
      end
      rangeNm[ship.guid] = rangeNm[ship.guid] or 0
      table.insert(shipList, ship)
    end
    AcvWave.update(params.amphibOps or buildAmphibOps(), params.zone or buildZone(), zoneState,
      { ships = shipList, currentTime = params.currentTime or 0 })
    return zoneState
  end

  ---@param plan {course: table, beachLaneId?: string, slot?: integer}
  local function planCourse(plan)
    stubReserveCourse.returns(plan)
  end

  describe("update quota", function()
    it("should give each ACV type its own full capacity at first", function()
      update({ ships = { (buildCargoShip(9, 9)) }, zone = buildZoneWithCapacity({ zbd05 = 4, ztd05 = 4 }) })

      assert.stub(stubAddUnit).was.called(8)
    end)

    it("should round a fractional capacity down to a whole quota", function()
      update({ ships = { (buildCargoShip(9, 0)) }, zone = buildZoneWithCapacity({ zbd05 = 2.5 }) })

      assert.stub(stubAddUnit).was.called(2)
    end)

    it("should count living ACVs launched earlier against the quota", function()
      local zoneState = newZoneState()
      prelaunch(zoneState, "zbd05", 3)

      update({ ships = { (buildCargoShip(9, 9)) }, zone = buildZoneWithCapacity({ zbd05 = 4, ztd05 = 4 }), zoneState = zoneState })

      assert.stub(stubAddUnit).was.called(5)
    end)

    it("should share the quota between ships released in the same tick", function()
      update({
        ships = { buildCargoShip(2, 0, { guid = "SHIP-001" }), (buildCargoShip(2, 0, { guid = "SHIP-002" })) },
        zone = buildZoneWithCapacity({ zbd05 = 3 }),
      })

      assert.stub(stubAddUnit).was.called(3)
    end)

    it("should pause a type that reached capacity and keep the other open", function()
      local zoneState = newZoneState()
      prelaunch(zoneState, "zbd05", 2)
      local ship, deleted = buildCargoShip(5, 5)

      update({ ships = { ship }, zone = buildZoneWithCapacity({ zbd05 = 2, ztd05 = 2 }), zoneState = zoneState })

      assert.are.same({ "CARGO-ZTD-1", "CARGO-ZTD-2" }, deleted)
    end)

    ---Fill the zone at t=100 so the wave pauses, then apply losses and tick again
    ---@param losses integer ZBD-05 lost after the pause
    ---@param currentTime number Time of the second tick
    ---@return integer # ACVs released by the second tick
    local function releaseAfterPause(losses, currentTime)
      local zoneState = newZoneState()
      local zone = buildZoneWithCapacity({ zbd05 = 4 })
      prelaunch(zoneState, "zbd05", 4)
      update({ ships = { (buildCargoShip(9, 0)) }, zone = zone, zoneState = zoneState, currentTime = 100 })
      kill(zoneState, "zbd05", losses)
      TrackedUnits.removeMissing(zoneState)
      local before = #stubAddUnit.calls

      update({ ships = { (buildCargoShip(9, 0)) }, zone = zone, zoneState = zoneState, currentTime = currentTime })

      return #stubAddUnit.calls - before
    end

    it("should stay paused when losses are below lossRatio and hold time has not passed", function()
      assert.are.equal(0, releaseAfterPause(1, 200))
    end)

    it("should resume and refill to capacity when alive drops below (1 - lossRatio)", function()
      assert.are.equal(3, releaseAfterPause(3, 200))
    end)

    it("should resume after holdSec even without heavy losses", function()
      assert.are.equal(1, releaseAfterPause(1, 700))
    end)

    it("should resume exactly when holdSec has passed, not one second earlier", function()
      assert.are.equal(0, releaseAfterPause(1, 699))
      assert.are.equal(1, releaseAfterPause(1, 700))
    end)

  end)

  describe("update spawning", function()
    it("should hold the ship's ACVs aboard while no lane takes them", function()
      stubHasEnterableLane.returns(false)
      local wasRTB = false
      local ship, deleted = buildCargoShip(2, 2, { RTB = function() wasRTB = true end })

      update({ ships = { ship } })

      assert.stub(stubAddUnit).was_not.called()
      assert.are.same({}, deleted)
      assert.is_false(wasRTB)
    end)

    it("should launch both ZBD and ZTD vehicles", function()
      update({ ships = { (buildCargoShip(2, 2)) } })

      assert.stub(stubAddUnit).was.called(4)
      assert.stub(stubSetDoctrine).was.called(4)
    end)

    it("should launch the carried type when the other one is not aboard", function()
      update({ ships = { (buildCargoShip(0, 2)) } })

      assert.stub(stubAddUnit).was.called(2)
      assert.are.equal("ZTD-05", stubAddUnit.calls[1].vals[1].name)
    end)

    it("should log the zone, guid, beach lane and slot of each launched ACV without coordinates", function()
      planCourse({ course = DESTINATION, beachLaneId = "B2", slot = 3 })

      update({ ships = { (buildCargoShip(1, 0)) } })

      local text = logStub.calls[1].vals[2]
      assert.truthy(text:find("zone=ZoneAlpha", 1, true))
      assert.truthy(text:find("guid=ACV-1", 1, true))
      assert.truthy(text:find("beachLane=B2", 1, true))
      assert.truthy(text:find("slot=3", 1, true))
      assert.is_nil(text:find("lat=", 1, true))
      assert.is_nil(text:find("lon=", 1, true))
    end)

    it("should set throttle to Full and assign the planned lane course", function()
      local course = { { latitude = 25.5, longitude = 121.5 } }
      planCourse({ course = course })

      update({ ships = { (buildCargoShip(0, 1)) } })

      assert.are.equal("Full", units["ACV-1"].throttle)
      assert.are.same(course, units["ACV-1"].course)
    end)

    it("should plan each spawned ACV's lane course from where it spawned", function()
      planCourse({ course = DESTINATION })

      local zoneState = update({ ships = { (buildCargoShip(1, 0)) } })

      assert.stub(stubReserveCourse).was.called(1)
      assert.are.same({
        guid = "ACV-1",
        launchPos = { latitude = 25.1, longitude = 121.1 },
        routeConfig = {},
      }, stubReserveCourse.calls[1].vals[2])
      assert.are.same({ "ACV-1" }, zoneState.acvWave.guids.zbd05)
    end)

    it("should fall back to the zone destination when no lane has room", function()
      local zoneState = update({ ships = { (buildCargoShip(1, 0)) } })

      assert.are.same(DESTINATION, units["ACV-1"].course)
      assert.are.same({ "ACV-1" }, zoneState.acvWave.guids.zbd05)
    end)

    local FAILURE_CASES = {
      { label = "adding a ZTD unit",            zbd = 0, ztd = 2, failAdd = true,  message = "unit=ZTD%-05 reason=add_unit_failed" },
      { label = "setting doctrine for a ZTD",   zbd = 0, ztd = 2, failAdd = false, message = "unit=ZTD%-05 reason=set_doctrine_failed" },
      { label = "adding a ZBD unit",            zbd = 2, ztd = 0, failAdd = true,  message = "unit=ZBD%-05 reason=add_unit_failed" },
      { label = "setting doctrine for a ZBD",   zbd = 2, ztd = 0, failAdd = false, message = "unit=ZBD%-05 reason=set_doctrine_failed" },
    }

    for _, case in ipairs(FAILURE_CASES) do
      it("should log the failure and stop the batch when " .. case.label .. " fails", function()
        if case.failAdd then
          stubAddUnit.returns(nil)
        else
          stubSetDoctrine.returns(nil)
        end

        update({ ships = { (buildCargoShip(case.zbd, case.ztd)) } })

        assert.stub(stubAddUnit).was.called(1)
        assert.stub(errorStub).was.called(1)
        assert.truthy(string.find(errorStub.calls[1].vals[1], case.message))
      end)
    end

    it("should take at most each type's quota from cargo", function()
      local ship, deleted = buildCargoShip(2, 2)

      update({ ships = { ship }, zone = buildZoneWithCapacity({ zbd05 = 1, ztd05 = 1 }) })

      assert.are.same({ "CARGO-ZBD-1", "CARGO-ZTD-1" }, deleted)
    end)

    it("should not take more cargo than the batch size when the first type already fills it", function()
      local ship, deleted = buildCargoShip(2, 2)

      update({ ships = { ship }, amphibOps = buildAmphibOps({ launchBatchSize = 2 }) })

      assert.are.same({ "CARGO-ZBD-1", "CARGO-ZBD-2" }, deleted)
    end)

    it("should space the ACVs along the zone heading by the configured spacing", function()
      update({ ships = { (buildCargoShip(2, 0)) } })

      -- The first ACV starts at the ship, the next one a spacing further along the heading
      local request = stubGetPoint.calls[2].vals[1]
      assert.are.equal(90, request.bearing)
      assert.are.equal(0.5, request.distance)
    end)

    it("should teleport a new ACV to the end of its lane course instead of giving it the course", function()
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      planCourse({ course = { { latitude = 25.5, longitude = 121.5 }, { latitude = 25.6, longitude = 121.6 } } })

      update({
        ships = { (buildCargoShip(1, 0)) },
        amphibOps = buildAmphibOps(nil, { enabled = true, teleportLanding = true }),
      })

      assert.stub(stubSetUnit).was.called_with({ guid = "ACV-1", latitude = 25.6, longitude = 121.6 })
      assert.is_nil(units["ACV-1"].course)
    end)

    describe("breachers", function()
      local SEATS = { { beachLaneId = "W1-B1", slot = 1 }, { beachLaneId = "W1-B2", slot = 4 } }
      local ROUTE_CONFIG = {
        deployLineNm = 12, launchLineNm = 3, assaultLineNm = 2,
        waterLaneSpacingM = 750, beachLaneOffsetsM = { -180, -60, 60, 180 }, shoreStandoffM = 100,
        columnSpacingM = 100, queueDepth = 5, queueSpacingM = 50, laneTieNm = 0.5, laneTieM = 100, arrivalNm = 0.1,
      }

      ---@param seats table[]
      ---@return table
      local function buildBreacherZoneState(seats)
        return ZoneStateFixture({
          phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING,
          breacherSeats = { ["SHIP-001"] = seats },
          lanes = LaneGeometry.buildLanes({
            origin = { latitude = 25.0, longitude = 121.0 }, bearing = 150, count = 1,
            inlandDepthM = 400, exitDepthM = 700, rallyDepthM = 1700,
            areaMarginM = 60, routeConfig = ROUTE_CONFIG,
          }),
        })
      end

      ---@return table
      local function buildBreacherAmphibOps()
        local amphibOps = buildAmphibOps()
        amphibOps.route = ROUTE_CONFIG
        return amphibOps
      end

      ---@param zoneState table
      ---@param index integer
      ---@return table
      local function beachLane(zoneState, index)
        return zoneState.lanes.waterLanes[1].beachLanes[index]
      end

      it("should launch the ship's marked breachers first, even when the wave quota is spent", function()
        local ship, deleted = buildCargoShip(3, 0)
        local zoneState = buildBreacherZoneState({ { beachLaneId = "W1-B1", slot = 1 }, { beachLaneId = "W1-B1", slot = 2 } })

        update({
          ships = { ship }, zone = buildZoneWithCapacity({ zbd05 = 0, ztd05 = 0 }),
          zoneState = zoneState, amphibOps = buildBreacherAmphibOps(),
        })

        assert.are.equal(2, #deleted)
        assert.are.equal("ZBD-05-BREACH", stubAddUnit.calls[1].vals[1].name)
        assert.are.same({ "ACV-1", "ACV-2" }, zoneState.acvWave.guids.zbd05)
        assert.are.same({ beachLaneId = "W1-B1", slot = 2, phase = "toShore" }, zoneState.breachers["ACV-2"])
        assert.is_nil(zoneState.breacherSeats["SHIP-001"])
      end)

      it("should stop a breacher at S_lane when its lane is still blocked", function()
        local zoneState = buildBreacherZoneState({ SEATS[1] })

        update({
          ships = { (buildCargoShip(1, 0)) }, zone = buildZoneWithCapacity({ zbd05 = 0, ztd05 = 0 }),
          zoneState = zoneState, amphibOps = buildBreacherAmphibOps(),
        })

        local course = units["ACV-1"].course
        assert.are.same(beachLane(zoneState, 1).shorePoint, course[#course])
        assert.are.equal("toShore", zoneState.breachers["ACV-1"].phase)
        assert.are.equal("ACV-1", zoneState.parkingSlots["W1-B1"][1])
      end)

      it("should drive a breacher to its front slot when the lane's obstacles are cleared", function()
        local zoneState = buildBreacherZoneState({ { beachLaneId = "W1-B1", slot = 2 } })
        beachLane(zoneState, 1).phase = constants.BEACH_LANE_PHASES.OBSTACLE_CLEARED

        update({
          ships = { (buildCargoShip(1, 0)) }, zone = buildZoneWithCapacity({ zbd05 = 0, ztd05 = 0 }),
          zoneState = zoneState, amphibOps = buildBreacherAmphibOps(),
        })

        local course = units["ACV-1"].course
        assert.are.same(RoutePlanner.buildSlotPoint(beachLane(zoneState, 1), 2, ROUTE_CONFIG), course[#course])
        assert.are.equal("toFront", zoneState.breachers["ACV-1"].phase)
        assert.are.same({ false, "ACV-1" }, zoneState.parkingSlots["W1-B1"])
      end)

      it("should report each launched breacher with its seat lane and slot under a Launch breachers header", function()
        update({
          amphibOps = buildBreacherAmphibOps(),
          ships = { (buildCargoShip(2, 0)) },
          zone = buildZoneWithCapacity({ zbd05 = 0, ztd05 = 0 }),
          zoneState = buildBreacherZoneState(SEATS),
        })

        local text = logStub.calls[1].vals[2]
        assert.truthy(text:find("Launch breachers", 1, true))
        assert.truthy(text:find("zone=ZoneAlpha", 1, true))
        assert.truthy(text:find("unit=ZBD-05-BREACH guid=ACV-1 beachLane=W1-B1 slot=1", 1, true))
        assert.truthy(text:find("unit=ZBD-05-BREACH guid=ACV-2 beachLane=W1-B2 slot=4", 1, true))
      end)

      it("should count a launched breacher against the zone's ZBD-05 guids and the wave quota", function()
        planCourse({ course = DESTINATION })

        local zoneState = update({
          amphibOps = buildBreacherAmphibOps(),
          ships = { (buildCargoShip(3, 0)) },
          zone = buildZoneWithCapacity({ zbd05 = 3, ztd05 = 0 }),
          zoneState = buildBreacherZoneState({ SEATS[1] }),
        })

        assert.are.same({ "ACV-1", "ACV-2", "ACV-3" }, zoneState.acvWave.guids.zbd05)
        assert.are.equal("ZBD-05-BREACH", stubAddUnit.calls[1].vals[1].name)
        assert.are.equal("ZBD-05", stubAddUnit.calls[2].vals[1].name)
        assert.stub(stubAddUnit).was.called(3)
      end)

      it("should log a failed breacher spawn and still try the next seat", function()
        stubAddUnit.returns(nil)

        update({
          ships = { (buildCargoShip(2, 0)) },
          zone = buildZoneWithCapacity({ zbd05 = 0, ztd05 = 0 }),
          zoneState = buildBreacherZoneState(SEATS),
        })

        assert.stub(stubAddUnit).was.called(2)
        assert.stub(errorStub).was.called(1)
        local text = errorStub.calls[1].vals[1]
        assert.truthy(text:find("Launch breachers", 1, true))
        assert.truthy(text:find("fail=2", 1, true))
        assert.truthy(string.find(text, "unit=ZBD%-05%-BREACH reason=add_unit_failed"))
      end)

      it("should log a breacher whose doctrine could not be set", function()
        stubSetDoctrine.returns(nil)

        local zoneState = update({
          ships = { (buildCargoShip(1, 0)) },
          zone = buildZoneWithCapacity({ zbd05 = 0, ztd05 = 0 }),
          zoneState = buildBreacherZoneState({ SEATS[1] }),
        })

        assert.stub(errorStub).was.called(1)
        assert.truthy(string.find(errorStub.calls[1].vals[1], "unit=ZBD%-05%-BREACH reason=set_doctrine_failed"))
        assert.are.same({}, zoneState.breachers)
      end)

      it("should warn when the ship holds fewer ZBD-05 than marked seats", function()
        local warnStub = stub(Logger, "warn")

        update({
          amphibOps = buildBreacherAmphibOps(),
          ships = { (buildCargoShip(1, 0)) },
          zone = buildZoneWithCapacity({ zbd05 = 0, ztd05 = 0 }),
          zoneState = buildBreacherZoneState(SEATS),
        })

        local text = logStub.calls[1].vals[2]
        assert.truthy(text:find("reason=breacher_cargo_short", 1, true))
        assert.truthy(text:find("seats=2", 1, true))
        assert.truthy(text:find("launched=1", 1, true))
        assert.stub(warnStub).was_not.called()
      end)
    end)

    it("should report the launched ACVs under a Launch ACV header", function()
      planCourse({ course = DESTINATION, beachLaneId = "B2", slot = 3 })

      update({ ships = { (buildCargoShip(1, 1)) } })

      local text = logStub.calls[1].vals[2]
      assert.truthy(text:find("Launch ACV", 1, true))
      assert.truthy(text:find("ship=Type 072A", 1, true))
      assert.truthy(text:find("unit=ZBD-05 guid=ACV-1", 1, true))
      assert.truthy(text:find("unit=ZTD-05 guid=ACV-2", 1, true))
    end)
  end)

  describe("update ships", function()
    it("should hold a ship in place once it reaches its launch station", function()
      local ship = buildCargoShip(1, 0, { course = { STATION }, manualSpeed = 10 })

      update({ ships = { ship } })

      assert.is_nil(ship.course)
      assert.are.equal(0, ship.manualSpeed)
      assert.is_true(ship.holdposition)
    end)

    it("should keep the ACVs aboard while the ship is still sailing to its station", function()
      local course = { STATION }
      local ship = buildCargoShip(2, 2, { course = course })
      rangeNm[ship.guid] = ARRIVAL_NM

      update({ ships = { ship } })

      assert.stub(stubAddUnit).was_not.called()
      assert.are.equal(course, ship.course)
    end)

    it("should release from every ship on its station", function()
      update({ ships = { buildCargoShip(1, 0, { guid = "SHIP-001" }), (buildCargoShip(1, 0, { guid = "SHIP-002" })) } })

      assert.stub(stubAddUnit).was.called(2)
    end)

    it("should skip a ship that was never sent to a launch station of the zone", function()
      update({ ships = { (buildCargoShip(2, 2)) }, unstationed = { ["SHIP-001"] = true } })

      assert.stub(stubAddUnit).was_not.called()
    end)

    local SHIP_CASES = {
      { label = "Type 071",               overrides = { dbid = constants.PLATFORMS.TYPE_071 },                    isReleased = true },
      { label = "Type 072III",            overrides = { dbid = constants.PLATFORMS.TYPE_072III },                 isReleased = true },
      { label = "Type 072A",              overrides = { dbid = constants.PLATFORMS.TYPE_072A },                   isReleased = true },
      { label = "Type 073A",              overrides = { dbid = constants.PLATFORMS.TYPE_073A },                   isReleased = true },
      { label = "a ship named Ferry",     overrides = { name = "Ferry", dbid = 99999 },                           isReleased = true },
      { label = "an unrecognized ship",   overrides = { name = "Destroyer", dbid = 99999 },                       isReleased = false },
      { label = "a Type 529 minesweeper", overrides = { name = "Type 529", dbid = constants.PLATFORMS.TYPE_082 }, isReleased = false },
      { label = "a Type 075 LHD",         overrides = { name = "Type075", dbid = constants.PLATFORMS.TYPE_075 },  isReleased = false },
    }

    for _, case in ipairs(SHIP_CASES) do
      it("should " .. (case.isReleased and "" or "not ") .. "release ACVs from " .. case.label, function()
        update({ ships = { (buildCargoShip(1, 0, case.overrides)) } })

        assert.stub(stubAddUnit).was.called(case.isReleased and 1 or 0)
      end)
    end

    it("should host an empty ship back to base and RTB it", function()
      local wasRTB = false
      local ship, deleted = buildCargoShip(0, 0, { RTB = function(self, force) wasRTB = force and not self.holdposition end })
      table.insert(ship.cargo[1].cargo, { guid = "MC-1", dbid = constants.PLATFORMS.MC })

      update({ ships = { ship } })

      assert.is_true(wasRTB)
      assert.are.same({}, deleted)
      assert.stub(stubHost).was.called_with({ HostedUnitNameOrID = ship.guid, SelectedBaseNameOrID = "BASE-001" })
    end)

    it("should not RTB an empty ship that could not be hosted to its base", function()
      local wasRTB = false
      stubHost.returns(false)

      update({ ships = { (buildCargoShip(0, 0, { RTB = function() wasRTB = true end })) } })

      assert.is_false(wasRTB)
    end)

    it("should keep the ship and its cargo on station when the wave is paused", function()
      local wasRTB = false
      local ship, deleted = buildCargoShip(2, 2, { RTB = function() wasRTB = true end })

      update({ ships = { ship }, zone = buildZoneWithCapacity({ zbd05 = 0, ztd05 = 0 }) })

      assert.are.same({}, deleted)
      assert.is_false(wasRTB)
      assert.is_true(ship.holdposition)
      assert.stub(stubHost).was_not.called()
    end)
  end)

  describe("first wave latch", function()
    local zone = buildZoneWithCapacity({ zbd05 = 4, ztd05 = 4 })

    ---@param zoneState table
    ---@param currentTime number
    ---@return boolean
    local function tickFirstWave(zoneState, currentTime)
      AcvWave.update(buildAmphibOps(), zone, zoneState, { ships = {}, currentTime = currentTime })
      return zoneState.acvWave.isFirstWaveFull
    end

    it("should be false until every type reaches capacity", function()
      local zoneState = newZoneState()
      prelaunch(zoneState, "zbd05", 4)
      prelaunch(zoneState, "ztd05", 3)

      assert.is_false(tickFirstWave(zoneState, 0))
    end)

    it("should release after the wait times out", function()
      local zoneState = newZoneState()
      prelaunch(zoneState, "zbd05", 1)

      assert.is_false(tickFirstWave(zoneState, 0))
      assert.is_false(tickFirstWave(zoneState, 999))
      assert.is_true(tickFirstWave(zoneState, 1000))
    end)

    it("should record that the first wave is full once the wait times out", function()
      local zoneState = newZoneState()
      prelaunch(zoneState, "zbd05", 1)
      tickFirstWave(zoneState, 0)

      tickFirstWave(zoneState, 1000)

      assert.is_true(zoneState.acvWave.isFirstWaveFull)
    end)

    it("should latch true even after losses", function()
      local zoneState = newZoneState()
      prelaunch(zoneState, "zbd05", 4)
      prelaunch(zoneState, "ztd05", 4)
      assert.is_true(tickFirstWave(zoneState, 0))

      kill(zoneState, "zbd05", 1)

      assert.is_true(tickFirstWave(zoneState, 0))
    end)
  end)

  describe("hasUnreleasedACV", function()
    ---@param ship table
    ---@param isStationed boolean
    ---@return boolean
    local function hasUnreleasedACV(ship, isStationed)
      units[ship.guid] = ship
      local zoneState = newZoneState()
      if isStationed then
        zoneState.launchStations[ship.guid] = STATION
      end
      return AcvWave.hasUnreleasedACV(zoneState, { ship })
    end

    it("should return true when a stationed ship still carries a single ZBD", function()
      assert.is_true(hasUnreleasedACV(buildCargoShip(1, 0), true))
    end)

    it("should return true when a stationed ship still carries a single ZTD", function()
      assert.is_true(hasUnreleasedACV(buildCargoShip(0, 1), true))
    end)

    it("should count a loaded ship still sailing to its station", function()
      rangeNm["SHIP-001"] = 5

      assert.is_true(hasUnreleasedACV(buildCargoShip(1, 1, { course = { STATION } }), true))
    end)

    it("should return false when the ship carries no ZBD or ZTD", function()
      local ship = buildCargoShip(0, 0)
      table.insert(ship.cargo[1].cargo, { guid = "C-1", dbid = constants.PLATFORMS.PLL05 })

      assert.is_false(hasUnreleasedACV(ship, true))
    end)

    it("should ignore a loaded ship with no launch station in the zone", function()
      assert.is_false(hasUnreleasedACV(buildCargoShip(1, 1), false))
    end)

    it("should ignore a loaded ship that is not an LST or ferry", function()
      assert.is_false(hasUnreleasedACV(buildCargoShip(1, 1, { dbid = 1, name = "Destroyer" }), true))
    end)
  end)
end)

describe("AcvWave.assignBreacherSeats", function()
  autoRevert(before_each, after_each)

  local LANE_PHASES = constants.BEACH_LANE_PHASES
  local ORIGIN = { latitude = 25.0, longitude = 121.0 }
  local BEARING = 150
  local frame = { origin = ORIGIN, bearing = BEARING }
  local zone = { name = "Sishu", movement = { holdingAreas = { deployLine = { "RP-LST" }, mothership = { "RP-ANC" } } } }

  local logStub
  ---@type table<string, table>
  local units

  ---@return SBJ__RouteConfig
  local function buildRouteConfig()
    return {
      deployLineNm = 12, launchLineNm = 3, assaultLineNm = 2,
      waterLaneSpacingM = 750, beachLaneOffsetsM = { -180, -60, 60, 180 }, shoreStandoffM = 100,
      columnSpacingM = 100, queueDepth = 5, queueSpacingM = 50, laneTieNm = 0.5, laneTieM = 100, arrivalNm = 0.1,
    }
  end

  ---@return table
  local function buildConfig()
    return {
      route = buildRouteConfig(),
      obstacle = { cellSizeM = 50, clearSec = 600 },
      landMine = { breachersPerLane = 2, clearSec = 900 },
    }
  end

  ---@return SBJ__ZoneState
  local function buildZoneState()
    return ZoneStateFixture({
      lanes = LaneGeometry.buildLanes({
        origin = ORIGIN, bearing = BEARING, count = 1,
        inlandDepthM = 400, exitDepthM = 700, rallyDepthM = 1700,
        areaMarginM = 60, routeConfig = buildRouteConfig(),
      }),
      obstacle = { cells = {} },
    })
  end

  ---@param zoneState SBJ__ZoneState
  ---@param index integer
  ---@return SBJ__BeachLaneEntry
  local function beachLane(zoneState, index)
    return zoneState.lanes.waterLanes[1].beachLanes[index]
  end

  ---@param guid string
  ---@param lateral number
  ---@param zbd integer ZBD-05 cargo aboard
  ---@return table
  local function addShip(guid, lateral, zbd)
    local pos = LaneGeometry.buildPoint(frame, -20000, lateral)
    local cargo = {}
    for i = 1, zbd do table.insert(cargo, { guid = guid .. "-ZBD-" .. i, dbid = constants.PLATFORMS.ZBD05 }) end
    units[guid] = {
      guid = guid, latitude = pos.latitude, longitude = pos.longitude,
      cargo = { [1] = { cargo = cargo } },
      inArea = function() return true end,
    }
    return units[guid]
  end

  ---@param text string
  ---@return boolean
  local function hasLog(text)
    for _, call in ipairs(logStub.calls) do
      if type(call.vals[2]) == "string" and call.vals[2]:find(text, 1, true) then
        return true
      end
    end
    return false
  end

  before_each(function()
    units = {}
    logStub = stub(Logger, "log")
    stub(Logger, "error")
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return units[guid] end)
  end)

  describe("assignBreacherSeats", function()
    it("should seat each lane's breachers aboard the ship nearest the lane", function()
      local zoneState = buildZoneState()
      local ships = { addShip("LST-L", -300, 4), addShip("LST-R", 300, 4) }

      AcvWave.assignBreacherSeats(buildConfig(), zone, zoneState, ships)

      assert.are.same({
        { beachLaneId = "W1-B1", slot = 1 }, { beachLaneId = "W1-B1", slot = 2 },
        { beachLaneId = "W1-B2", slot = 1 }, { beachLaneId = "W1-B2", slot = 2 },
      }, zoneState.breacherSeats["LST-L"])
      assert.are.equal(4, #zoneState.breacherSeats["LST-R"])
      assert.are.equal(2, beachLane(zoneState, 4).breacherSlots)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 4).phase)
    end)

    it("should seal lanes left without a seat when the ships carry too few ZBD-05s, and warn", function()
      local zoneState = buildZoneState()

      AcvWave.assignBreacherSeats(buildConfig(), zone, zoneState, { addShip("LST-L", -300, 3) })

      assert.are.equal(2, beachLane(zoneState, 1).breacherSlots)
      assert.are.equal(1, beachLane(zoneState, 2).breacherSlots)
      assert.are.equal(LANE_PHASES.BLOCKED, beachLane(zoneState, 2).phase)
      assert.are.equal(LANE_PHASES.SEALED, beachLane(zoneState, 3).phase)
      assert.are.equal(LANE_PHASES.SEALED, beachLane(zoneState, 4).phase)
      assert.is_true(hasLog("breachers_short"))
      assert.is_true(hasLog("beachLane=W1-B3 event=sealed"))
    end)

  end)
end)
