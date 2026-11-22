---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- LandingOps AcvWave Unit Tests
local AcvWave = require("src.modules.landingOps.acvWave")
local Breacher = require("src.modules.landingOps.breacher")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local RoutePlanner = require("src.modules.landingOps.routePlanner")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("AcvWave", function()
  autoRevert(before_each, after_each)

  ---@type table<string, true>
  local aliveSet

  before_each(function()
    aliveSet = {}
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
      return aliveSet[guid] and { guid = guid } or nil
    end)
  end)

  local CONFIG = { capacity = { zbd05 = 4, ztd05 = 4 }, lossRatio = 0.5, holdSec = 600, hovercraftWaitSec = 1000 }

  ---@param zoneState table
  ---@param key string
  ---@param count integer
  local function launch(zoneState, key, count)
    for i = 1, count do
      local guid = key .. "-" .. i .. "-" .. #(zoneState.acv.guids[key] or {})
      aliveSet[guid] = true
      AcvWave.addACV(zoneState, key, guid)
    end
  end

  it("should give each ACV type its own full capacity at first", function()
    local zoneState = ZoneStateFixture({})

    assert.are.same({ zbd05 = 4, ztd05 = 4 }, AcvWave.getQuota(zoneState, CONFIG, 0))
  end)

  it("should round a fractional capacity down to a whole quota", function()
    local zoneState = ZoneStateFixture({})
    local config = { capacity = { zbd05 = 112 / 3 }, lossRatio = 0.5, holdSec = 600, hovercraftWaitSec = 1000 }
    launch(zoneState, "zbd05", 3)

    assert.are.same({ zbd05 = 34 }, AcvWave.getQuota(zoneState, config, 0))
  end)

  it("should reduce the quota by ACVs already launched this tick", function()
    local zoneState = ZoneStateFixture({})
    launch(zoneState, "zbd05", 3)

    assert.are.same({ zbd05 = 1, ztd05 = 4 }, AcvWave.getQuota(zoneState, CONFIG, 0))
  end)

  it("should pause a type that reached capacity and keep the other open", function()
    local zoneState = ZoneStateFixture({})
    launch(zoneState, "zbd05", 4)

    local quota = AcvWave.getQuota(zoneState, CONFIG, 100)

    assert.are.equal(0, quota.zbd05)
    assert.are.equal(4, quota.ztd05)
    assert.are.equal(100, zoneState.acv.pausedAt.zbd05)
  end)

  it("should stay paused when losses are below lossRatio and hold time has not passed", function()
    local zoneState = ZoneStateFixture({})
    launch(zoneState, "zbd05", 4)
    AcvWave.getQuota(zoneState, CONFIG, 100)
    aliveSet[zoneState.acv.guids.zbd05[1]] = nil -- 3 of 4 alive, threshold is 2

    assert.are.equal(0, AcvWave.getQuota(zoneState, CONFIG, 200).zbd05)
  end)

  it("should resume and refill to capacity when alive drops below (1 - lossRatio)", function()
    local zoneState = ZoneStateFixture({})
    launch(zoneState, "zbd05", 4)
    AcvWave.getQuota(zoneState, CONFIG, 100)
    aliveSet[zoneState.acv.guids.zbd05[1]] = nil
    aliveSet[zoneState.acv.guids.zbd05[2]] = nil
    aliveSet[zoneState.acv.guids.zbd05[3]] = nil -- 1 of 4 alive

    local quota = AcvWave.getQuota(zoneState, CONFIG, 200)

    assert.are.equal(3, quota.zbd05)
    assert.is_nil(zoneState.acv.pausedAt.zbd05)
    assert.are.equal(1, #zoneState.acv.guids.zbd05)
  end)

  it("should resume after holdSec even without heavy losses", function()
    local zoneState = ZoneStateFixture({})
    launch(zoneState, "zbd05", 4)
    AcvWave.getQuota(zoneState, CONFIG, 100)
    aliveSet[zoneState.acv.guids.zbd05[1]] = nil

    assert.are.equal(1, AcvWave.getQuota(zoneState, CONFIG, 700).zbd05)
  end)

  it("should resume exactly when holdSec has passed, not one second earlier", function()
    local zoneState = ZoneStateFixture({})
    launch(zoneState, "zbd05", 4)
    AcvWave.getQuota(zoneState, CONFIG, 100)
    aliveSet[zoneState.acv.guids.zbd05[1]] = nil

    assert.are.equal(0, AcvWave.getQuota(zoneState, CONFIG, 699).zbd05)
    assert.are.equal(1, AcvWave.getQuota(zoneState, CONFIG, 700).zbd05)
  end)

  it("should free the parking slot of an ACV that is no longer found", function()
    local zoneState = ZoneStateFixture({ laneSlots = { ["W1-B1"] = { "ACV-DEAD" } } })
    AcvWave.addACV(zoneState, "zbd05", "ACV-DEAD")

    AcvWave.getQuota(zoneState, CONFIG, 0)

    assert.are.same({ false }, zoneState.laneSlots["W1-B1"])
  end)

  describe("buildZoneWaveConfig", function()
    it("should take the cap from the zone and keep the shared settings", function()
      local waveConfig = { lossRatio = 0.5, holdSec = 600 }
      local zone = { landing = { acv = { capacity = { zbd05 = 28, ztd05 = 28 } } } }

      local config = AcvWave.buildZoneWaveConfig(waveConfig, zone)

      assert.are.same({ zbd05 = 28, ztd05 = 28 }, config.capacity)
      assert.are.equal(0.5, config.lossRatio)
      assert.is_nil(waveConfig.capacity)
    end)
  end)

  describe("isFirstWaveFull", function()
    it("should be false until every type reaches capacity", function()
      local zoneState = ZoneStateFixture({})
      launch(zoneState, "zbd05", 4)
      launch(zoneState, "ztd05", 3)

      assert.is_false(AcvWave.isFirstWaveFull(zoneState, CONFIG, 0))
    end)

    it("should release after the wait times out", function()
      local zoneState = ZoneStateFixture({})
      launch(zoneState, "zbd05", 1)

      assert.is_false(AcvWave.isFirstWaveFull(zoneState, CONFIG, 0))
      assert.is_false(AcvWave.isFirstWaveFull(zoneState, CONFIG, 999))
      assert.is_true(AcvWave.isFirstWaveFull(zoneState, CONFIG, 1000))
    end)

    it("should record that the first wave is full once the wait times out", function()
      local zoneState = ZoneStateFixture({})
      launch(zoneState, "zbd05", 1)
      AcvWave.isFirstWaveFull(zoneState, CONFIG, 0)

      AcvWave.isFirstWaveFull(zoneState, CONFIG, 1000)

      assert.is_true(zoneState.acv.isFirstWaveFull)
    end)

    it("should latch true even after losses", function()
      local zoneState = ZoneStateFixture({})
      launch(zoneState, "zbd05", 4)
      launch(zoneState, "ztd05", 4)
      assert.is_true(AcvWave.isFirstWaveFull(zoneState, CONFIG, 0))

      aliveSet[zoneState.acv.guids.zbd05[1]] = nil
      assert.is_true(AcvWave.isFirstWaveFull(zoneState, CONFIG, 0))
    end)
  end)

  describe("release", function()
    local DESTINATION = { { latitude = 25.0, longitude = 121.0 } }
    local logStub, errorStub, stubGetPoint, stubAddUnit, stubSetDoctrine, stubReserveCourse, stubHasEnterableLane

    before_each(function()
      logStub = stub(Logger, "log")
      errorStub = stub(Logger, "error")
      stub(Logger, "warn")
      stub(GameApi, "ScenEdit_CurrentTime").returns(1000)
      stubReserveCourse = stub(RoutePlanner, "reserveCourse")
      stubHasEnterableLane = stub(RoutePlanner, "hasEnterableLane").returns(true)
      stubGetPoint = stub(GameApi, "World_GetPointFromBearing")
      stubAddUnit = stub(GameApi, "ScenEdit_AddUnit")
      stubSetDoctrine = stub(GameApi, "ScenEdit_SetDoctrine")
    end)

    ---Create a ship carrying the given number of ZBD and ZTD vehicles
    ---@param zbd integer
    ---@param ztd integer
    ---@return table ship
    ---@return string[] deleted GUIDs removed from the ship cargo
    local function buildCargoShip(zbd, ztd)
      local cargo, deleted = {}, {}
      for i = 1, zbd do table.insert(cargo, { guid = "CARGO-ZBD-" .. i, dbid = 241 }) end
      for i = 1, ztd do table.insert(cargo, { guid = "CARGO-ZTD-" .. i, dbid = 240 }) end
      local ship = { guid = "SHIP-001", name = "TestShip", latitude = 25.0, longitude = 121.0, IsDestroyed = false,
        cargo = { [1] = { cargo = cargo } } }
      ship.deleteUnitCargo = function(_, guid)
        table.insert(deleted, guid)
        return true
      end
      return ship, deleted
    end

    ---Release a batch from a ship in a zone whose cap per type equals quota.
    ---Every lane course request returns course; no course means no lane has room
    ---@param params {ship: table|nil, quota: table<string, integer>, num: integer, course?: table, beachLaneId?: string, slot?: integer, debug?: table, zoneState?: table}
    ---@return table|nil result
    ---@return table zoneState
    local function release(params)
      stubReserveCourse.returns(params.course and
        { course = params.course, beachLaneId = params.beachLaneId, slot = params.slot } or nil)
      local zone = {
        name = "ZoneAlpha",
        heading = 90,
        landing = { acv = { capacity = params.quota, destination = DESTINATION } },
      }
      local zoneState = params.zoneState or ZoneStateFixture()
      local amphibOps = {
        acvWave = { launchBatchSize = params.num, lossRatio = 0.5, holdSec = 600 },
        route = {},
        formation = { acvSpacingNm = 0.5 },
        debug = params.debug,
      }
      return AcvWave.release(amphibOps, zone, zoneState, params.ship), zoneState
    end

    ---Make successive placement requests resolve to the given locations
    ---@param locations table[]
    local function placeAt(locations)
      local calls = 0
      stubGetPoint.invokes(function()
        calls = calls + 1
        return locations[calls]
      end)
    end

    it("should hold the ship's ACVs aboard while no lane takes them before its breachers", function()
      stubHasEnterableLane.returns(false)

      local result = release({ ship = buildCargoShip(2, 2), quota = { zbd05 = 99, ztd05 = 99 }, num = 4 })

      assert.is_true(result.isPaused)
      assert.is_false(result.isEmpty)
      assert.stub(stubAddUnit).was_not.called()
    end)

    it("should launch both ZBD and ZTD vehicles and return total count", function()
      local locations = {
        { latitude = 25.1, longitude = 121.1 },
        { latitude = 25.2, longitude = 121.2 },
        { latitude = 25.3, longitude = 121.3 },
        { latitude = 25.4, longitude = 121.4 },
      }
      placeAt(locations)
      stubAddUnit.returns({ guid = "NEW-UNIT" })
      stubSetDoctrine.returns(true)

      local ship = buildCargoShip(2, 2)
      local params = {
        ship = ship,
        quota = { zbd05 = 99, ztd05 = 99 },
        course = { { latitude = 25.0, longitude = 121.0 } },
        num = 4,
      }

      local count = release(params).count

      assert.are.equal(4, count)
      assert.stub(stubAddUnit).was.called(4)
      assert.stub(stubSetDoctrine).was.called(4)
      assert.stub(logStub).was.called()
    end)

    it("should log the zone, guid, beach lane and slot of each launched ACV without coordinates", function()
      placeAt({ { latitude = 25.1, longitude = 121.1 } })
      stubAddUnit.returns({ guid = "NEW-UNIT" })
      stubSetDoctrine.returns(true)

      release({
        ship = buildCargoShip(1, 0),
        quota = { zbd05 = 99, ztd05 = 99 },
        course = { { latitude = 25.0, longitude = 121.0 } },
        beachLaneId = "B2",
        slot = 3,
        num = 1,
      })

      local text = logStub.calls[1].vals[2]
      assert.truthy(text:find("zone=ZoneAlpha", 1, true))
      assert.truthy(text:find("guid=NEW-UNIT", 1, true))
      assert.truthy(text:find("beachLane=B2", 1, true))
      assert.truthy(text:find("slot=3", 1, true))
      assert.is_nil(text:find("lat=", 1, true))
      assert.is_nil(text:find("lon=", 1, true))
    end)

    it("should launch only ZTD vehicles when ZBD cargo is zero", function()
      local locations = {
        { latitude = 25.1, longitude = 121.1 },
        { latitude = 25.2, longitude = 121.2 },
      }
      placeAt(locations)
      stubAddUnit.returns({ guid = "NEW-UNIT" })
      stubSetDoctrine.returns(true)

      local ship = buildCargoShip(0, 2)
      local params = {
        ship = ship,
        quota = { zbd05 = 99, ztd05 = 99 },
        course = { { latitude = 25.0, longitude = 121.0 } },
        num = 2,
      }

      local count = release(params).count

      assert.are.equal(2, count)
    end)

    it("should launch only ZBD vehicles when ZTD cargo request is zero", function()
      local locations = {
        { latitude = 25.1, longitude = 121.1 },
        { latitude = 25.2, longitude = 121.2 },
      }
      placeAt(locations)
      stubAddUnit.returns({ guid = "NEW-UNIT" })
      stubSetDoctrine.returns(true)

      local ship = buildCargoShip(2, 0)
      local params = {
        ship = ship,
        quota = { zbd05 = 99, ztd05 = 99 },
        course = { { latitude = 25.0, longitude = 121.0 } },
        num = 2,
      }

      local count = release(params).count

      assert.are.equal(2, count)
    end)

    it("should set throttle to Full and assign destination course", function()
      local locations = { { latitude = 25.1, longitude = 121.1 } }
      placeAt(locations)
      local addedUnit = { guid = "NEW-UNIT", throttle = nil, course = nil }
      stubAddUnit.returns(addedUnit)
      stubSetDoctrine.returns(true)

      local destination = { { latitude = 25.0, longitude = 121.0 } }
      local ship = buildCargoShip(0, 1)
      local params = {
        ship = ship,
        quota = { zbd05 = 99, ztd05 = 99 },
        course = destination,
        num = 1,
      }

      release(params)

      assert.are.equal("Full", addedUnit.throttle)
      assert.are.same(destination, addedUnit.course)
    end)

    it("should return nil when ship is nil", function()
      local params = {
        ship = nil,
        quota = { zbd05 = 99, ztd05 = 99 },
        num = 2,
      }

      local result = release(params)

      assert.is_nil(result)
    end)

    it("should return nil when ship is destroyed", function()
      local ship = buildCargoShip(2, 2)
      ship.IsDestroyed = true
      local params = {
        ship = ship,
        quota = { zbd05 = 99, ztd05 = 99 },
        num = 2,
      }

      local result = release(params)

      assert.is_nil(result)
    end)

    it("should return nil when adding ZTD unit fails", function()
      local locations = { { latitude = 25.1, longitude = 121.1 } }
      placeAt(locations)
      stubAddUnit.returns(nil)

      local ship = buildCargoShip(0, 1)
      local params = {
        ship = ship,
        quota = { zbd05 = 99, ztd05 = 99 },
        course = { { latitude = 25.0, longitude = 121.0 } },
        num = 1,
      }

      local result = release(params)

      assert.is_nil(result.count)
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "unit=ZTD%-05 reason=add_unit_failed"))
    end)

    it("should return nil when setting doctrine fails for ZTD unit", function()
      local locations = { { latitude = 25.1, longitude = 121.1 } }
      placeAt(locations)
      stubAddUnit.returns({ guid = "NEW-UNIT" })
      stubSetDoctrine.returns(nil)

      local ship = buildCargoShip(0, 1)
      local params = {
        ship = ship,
        quota = { zbd05 = 99, ztd05 = 99 },
        course = { { latitude = 25.0, longitude = 121.0 } },
        num = 1,
      }

      local result = release(params)

      assert.is_nil(result.count)
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "unit=ZTD%-05 reason=set_doctrine_failed"))
    end)

    it("should return nil when adding ZBD unit fails", function()
      local locations = {
        { latitude = 25.1, longitude = 121.1 },
        { latitude = 25.2, longitude = 121.2 },
      }
      placeAt(locations)
      -- Only ZBD is carried; AddUnit fails for it
      stubAddUnit.returns(nil)

      local ship = buildCargoShip(1, 0)
      local params = {
        ship = ship,
        quota = { zbd05 = 99, ztd05 = 99 },
        course = { { latitude = 25.0, longitude = 121.0 } },
        num = 1,
      }

      local result = release(params)

      assert.is_nil(result.count)
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "unit=ZBD%-05 reason=add_unit_failed"))
    end)

    it("should return nil when setting doctrine fails for ZBD unit", function()
      local locations = {
        { latitude = 25.1, longitude = 121.1 },
        { latitude = 25.2, longitude = 121.2 },
      }
      placeAt(locations)
      stubAddUnit.returns({ guid = "NEW-UNIT" })
      stubSetDoctrine.returns(nil)

      local ship = buildCargoShip(1, 0)
      local params = {
        ship = ship,
        quota = { zbd05 = 99, ztd05 = 99 },
        course = { { latitude = 25.0, longitude = 121.0 } },
        num = 1,
      }

      local result = release(params)

      assert.is_nil(result.count)
      assert.stub(errorStub).was.called(1)
      assert.truthy(string.find(errorStub.calls[1].vals[1], "unit=ZBD%-05 reason=set_doctrine_failed"))
    end)

    it("should return zero when no cargo is available for deletion", function()
      local locations = {}
      placeAt(locations)

      local ship = buildCargoShip(0, 0)
      local params = {
        ship = ship,
        quota = { zbd05 = 99, ztd05 = 99 },
        course = { { latitude = 25.0, longitude = 121.0 } },
        num = 2,
      }

      local count = release(params).count

      assert.are.equal(0, count)
      assert.stub(stubAddUnit).was_not.called()
    end)

    -- An empty ship reports isEmpty so the caller can send it home
    it("should report isEmpty when the ship carries no ZBD or ZTD", function()
      local ship, deleted = buildCargoShip(0, 0)
      table.insert(ship.cargo[1].cargo, { guid = "MC-1", dbid = constants.PLATFORMS.MC })

      local result = release({
        ship = ship,
        num = 5,
        quota = { zbd05 = 99, ztd05 = 99 },
        course = {},
      })

      assert.are.same({ count = 0, isEmpty = true, isPaused = false }, result)
      assert.are.same({}, deleted)
    end)

    it("should report isPaused and keep cargo when the quota allows none of it", function()
      local ship, deleted = buildCargoShip(2, 2)

      local result = release({
        ship = ship,
        num = 5,
        quota = { zbd05 = 0, ztd05 = 0 },
        course = {},
      })

      assert.are.same({ count = 0, isEmpty = false, isPaused = true }, result)
      assert.are.same({}, deleted)
    end)

    it("should request at most each type's quota from cargo", function()
      placeAt({ { latitude = 25.1, longitude = 121.1 }, { latitude = 25.2, longitude = 121.2 } })
      stubAddUnit.returns({ guid = "NEW-UNIT" })
      stubSetDoctrine.returns(true)
      local ship, deleted = buildCargoShip(2, 2)

      local result = release({
        ship = ship,
        num = 5,
        quota = { zbd05 = 1, ztd05 = 1 },
        course = {},
      })

      assert.are.equal(2, result.count)
      assert.are.same({ "CARGO-ZBD-1", "CARGO-ZTD-1" }, deleted)
    end)

    it("should report a successful release as neither empty nor paused", function()
      placeAt({ { latitude = 25.1, longitude = 121.1 } })
      stubAddUnit.returns({ guid = "NEW-UNIT" })
      stubSetDoctrine.returns(true)

      local result = release({ ship = buildCargoShip(1, 0), num = 1, quota = { zbd05 = 5, ztd05 = 5 }, course = {} })

      assert.are.same({ count = 1, isEmpty = false, isPaused = false }, result)
    end)

    it("should not take more cargo than the batch size when the first type already fills it", function()
      placeAt({ { latitude = 25.1, longitude = 121.1 }, { latitude = 25.2, longitude = 121.2 } })
      stubAddUnit.returns({ guid = "NEW-UNIT" })
      stubSetDoctrine.returns(true)
      local ship, deleted = buildCargoShip(2, 2)

      local result = release({ ship = ship, num = 2, quota = { zbd05 = 99, ztd05 = 99 }, course = {} })

      assert.are.equal(2, result.count)
      assert.are.same({ "CARGO-ZBD-1", "CARGO-ZBD-2" }, deleted)
    end)

    it("should space the ACVs along the zone heading by the configured spacing", function()
      placeAt({ { latitude = 25.1, longitude = 121.1 }, { latitude = 25.2, longitude = 121.2 } })
      stubAddUnit.returns({ guid = "NEW-UNIT" })
      stubSetDoctrine.returns(true)

      release({ ship = buildCargoShip(2, 0), num = 2, quota = { zbd05 = 5, ztd05 = 5 }, course = {} })

      -- The first ACV starts at the ship, the next one a spacing further along the heading
      local request = stubGetPoint.calls[2].vals[1]
      assert.are.equal(90, request.bearing)
      assert.are.equal(0.5, request.distance)
    end)

    it("should teleport a new ACV to the end of its lane course instead of giving it the course", function()
      placeAt({ { latitude = 25.1, longitude = 121.1 } })
      local addedUnit = { guid = "NEW-UNIT" }
      stubAddUnit.returns(addedUnit)
      stubSetDoctrine.returns(true)
      local stubSetUnit = stub(GameApi, "ScenEdit_SetUnit")
      local course = { { latitude = 25.5, longitude = 121.5 }, { latitude = 25.6, longitude = 121.6 } }

      release({
        ship = buildCargoShip(1, 0),
        num = 1,
        quota = { zbd05 = 5, ztd05 = 5 },
        course = course,
        debug = { enabled = true, teleportLanding = true },
      })

      assert.stub(stubSetUnit).was.called_with({ guid = "NEW-UNIT", latitude = 25.6, longitude = 121.6 })
      assert.is_nil(addedUnit.course)
    end)

    it("should say whether a ship still carries ACV cargo, even a single vehicle", function()
      assert.is_true(AcvWave.hasCargo(buildCargoShip(1, 0)))
      assert.is_true(AcvWave.hasCargo(buildCargoShip(0, 1)))
      assert.is_false(AcvWave.hasCargo(buildCargoShip(0, 0)))
    end)

    it("should plan each spawned ACV's lane course and count it against its type", function()
      placeAt({ { latitude = 25.1, longitude = 121.1 } })
      local addedUnit = { guid = "NEW-UNIT", latitude = 25.1, longitude = 121.1 }
      stubAddUnit.returns(addedUnit)
      stubSetDoctrine.returns(true)
      local route = { { latitude = 25.5, longitude = 121.5 } }

      local _, zoneState = release({ ship = buildCargoShip(1, 0), num = 1, quota = { zbd05 = 5, ztd05 = 5 }, course = route })

      assert.stub(stubReserveCourse).was.called_with(zoneState, {
        guid = "NEW-UNIT",
        launchPos = { latitude = 25.1, longitude = 121.1 },
        routeConfig = {},
      })
      assert.are.same({ "NEW-UNIT" }, zoneState.acv.guids.zbd05)
      assert.are.same(route, addedUnit.course)
    end)

    it("should fall back to the zone destination when no lane has room", function()
      placeAt({ { latitude = 25.1, longitude = 121.1 } })
      local addedUnit = { guid = "NEW-UNIT" }
      stubAddUnit.returns(addedUnit)
      stubSetDoctrine.returns(true)

      local _, zoneState = release({ ship = buildCargoShip(1, 0), num = 1, quota = { zbd05 = 5, ztd05 = 5 } })

      assert.are.same(DESTINATION, addedUnit.course)
      assert.are.same({ "NEW-UNIT" }, zoneState.acv.guids.zbd05)
    end)

    it("should launch the ship's marked breachers first, even when the wave quota is spent", function()
      placeAt({ { latitude = 25.1, longitude = 121.1 }, { latitude = 25.2, longitude = 121.2 } })
      local added = 0
      stubAddUnit.invokes(function()
        added = added + 1
        return { guid = "BR-" .. added }
      end)
      stubSetDoctrine.returns(true)
      local breacherCourse = { { latitude = 25.5, longitude = 121.5 } }
      local stubLaunch = stub(Breacher, "launch").returns(breacherCourse)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return { guid = guid } end)
      local ship, deleted = buildCargoShip(3, 0)
      local seats = { { beachLaneId = "W1-B1", slot = 1 }, { beachLaneId = "W1-B1", slot = 2 } }

      local result, zoneState = release({
        ship = ship, num = 5, quota = { zbd05 = 0, ztd05 = 0 },
        zoneState = ZoneStateFixture({ breacherSeats = { ["SHIP-001"] = seats } }),
      })

      assert.is_true(result.isPaused)
      assert.are.equal(2, #deleted)
      assert.are.equal("ZBD-05-BREACH", stubAddUnit.calls[1].vals[1].name)
      assert.stub(stubLaunch).was.called(2)
      assert.are.same({ "BR-1", "BR-2" }, zoneState.acv.guids.zbd05)
      assert.is_nil(zoneState.breacherSeats["SHIP-001"])
    end)
  end)
end)

describe("AcvWave ship release", function()
  autoRevert(before_each, after_each)

  before_each(function()
    stub(Logger, "log")
    stub(Logger, "warn")
    stub(Logger, "error")
  end)

  ---Create a landing mission descriptor
  ---@param overrides? table
  ---@return table
  local function buildMission(overrides)
    local mission = {
      name = "TestMission",
      startTime = 3600,
    }
    if overrides then
      for k, v in pairs(overrides) do mission[k] = v end
    end
    return mission
  end

  ---Create an operational zone descriptor
  ---@param overrides? table
  ---@return table
  local function buildZone(overrides)
    local zone = {
      name = "ZoneAlpha",
      sags = {},
      heading = 270,
      movement = {
        holdingAreas = {
          deployLine = { "RP-LST-1", "RP-LST-2" },
          mothership = { "RP-ANC-1", "RP-ANC-2" },
        },
      },
      air = {
      },
      landing = {
        laneCenter = { "RP-CENTER" },
        boat = { missions = { buildMission({ name = "BoatMission1" }) } },
        lst = {
          speed = 10,
          distance = 5,
        },
        acv = {
          area = { "RP-ACV-1", "RP-ACV-2" },
          destination = { { latitude = 25.0, longitude = 121.0 } },
        },
      },
    }
    if overrides then
      for k, v in pairs(overrides) do
        if type(zone[k]) == "table" and (k == "movement" or k == "air" or k == "landing" or k == "fleet") then
          for groupKey, groupValue in pairs(v) do zone[k][groupKey] = groupValue end
        else
          zone[k] = v
        end
      end
    end
    return zone
  end

  ---Create an amphibOpsConfig
  ---@param overrides? table
  ---@return table
  local function buildAmphibOpsConfig(overrides)
    local config = {
      zones = { buildZone() },
    }
    if overrides then
      for k, v in pairs(overrides) do config[k] = v end
    end
    return config
  end

  ---Create a ship unit with sensible defaults
  ---@param overrides? table
  ---@return table
  local function buildUnit(overrides)
    local unit = {
      guid = "SHIP-001",
      name = "TestShip",
      dbid = constants.PLATFORMS.TYPE_071,
      type = "Ship",
      latitude = 25.0,
      longitude = 121.0,
      course = {},
      manualSpeed = 0,
      IsDestroyed = false,
      inArea = function() return false end,
      cargo = {
        [1] = {
          cargo = {
            { guid = "CARGO-ZBD-1", dbid = 241 },
            { guid = "CARGO-ZBD-2", dbid = 241 },
            { guid = "CARGO-ZTD-1", dbid = 240 },
            { guid = "CARGO-ZTD-2", dbid = 240 },
          },
        },
      },
      deleteUnitCargo = function() return true end,
    }
    if overrides then
      for k, v in pairs(overrides) do unit[k] = v end
    end
    return unit
  end

  describe("launchFromShip", function()
    ---@param phase string
    ---@return table zoneStates
    ---@return table zoneState
    local function buildZoneStates(phase)
      local zoneState = ZoneStateFixture({ phase = phase })
      return { ZoneAlpha = zoneState }, zoneState
    end

    ---Create a loaded LST inside the ACV area of ZoneAlpha
    ---@param overrides? table
    ---@return table
    local function buildLaunchShip(overrides)
      local ship = buildUnit({ inArea = function() return true end, RTB = function() end })
      for k, v in pairs(overrides or {}) do ship[k] = v end
      return ship
    end

    it("should release ACVs once the ship's zone reaches ASSAULT_LANDING", function()
      local ship = buildLaunchShip()
      local amphibOps = buildAmphibOpsConfig()
      local zoneStates, zoneState = buildZoneStates(constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING)
      local stubRelease = stub(AcvWave, "release").returns({ count = 2, isEmpty = false, isPaused = false })

      local result = AcvWave.launchFromShip(amphibOps, zoneStates, ship)

      assert.is_true(result)
      assert.stub(stubRelease).was.called_with(amphibOps, amphibOps.zones[1], zoneState, ship)
    end)

    it("should not release before the zone reaches ASSAULT_LANDING", function()
      local zoneStates = buildZoneStates(constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING)
      local stubRelease = stub(AcvWave, "release")

      local result = AcvWave.launchFromShip(buildAmphibOpsConfig(), zoneStates, buildLaunchShip())

      assert.is_false(result)
      assert.stub(stubRelease).was_not.called()
    end)

    it("should return false when the ship is in no zone's ACV area", function()
      local zoneStates = buildZoneStates(constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING)
      local stubRelease = stub(AcvWave, "release")

      local result = AcvWave.launchFromShip(buildAmphibOpsConfig(), zoneStates,
        buildLaunchShip({ inArea = function() return false end }))

      assert.is_false(result)
      assert.stub(stubRelease).was_not.called()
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
        local zoneStates = buildZoneStates(constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING)
        local stubRelease = stub(AcvWave, "release").returns({ count = 1, isEmpty = false, isPaused = false })

        local result = AcvWave.launchFromShip(buildAmphibOpsConfig(), zoneStates, buildLaunchShip(case.overrides))

        assert.are.equal(case.isReleased, result)
        assert.stub(stubRelease).was.called(case.isReleased and 1 or 0)
      end)
    end

    it("should release into the zone whose ACV area holds the ship", function()
      local zone1 = buildZone({ name = "ZoneAlpha" })
      local zone2 = buildZone({ name = "ZoneBravo" })
      local amphibOps = buildAmphibOpsConfig({ zones = { zone1, zone2 } })
      local zoneStates = {
        ZoneAlpha = { phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING },
        ZoneBravo = { phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING },
      }
      local ship = buildLaunchShip({ inArea = function(_, area) return area == zone2.landing.acv.area end })
      local stubRelease = stub(AcvWave, "release").returns({ count = 1, isEmpty = false, isPaused = false })

      AcvWave.launchFromShip(amphibOps, zoneStates, ship)

      assert.stub(stubRelease).was.called_with(amphibOps, zone2, zoneStates.ZoneBravo, ship)
    end)

    it("should release into the first zone when several ACV areas hold the ship", function()
      local zone1 = buildZone({ name = "ZoneAlpha" })
      local amphibOps = buildAmphibOpsConfig({ zones = { zone1, buildZone({ name = "ZoneBravo" }) } })
      local zoneStates = {
        ZoneAlpha = { phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING },
        ZoneBravo = { phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING },
      }
      local ship = buildLaunchShip()
      local stubRelease = stub(AcvWave, "release").returns({ count = 1, isEmpty = false, isPaused = false })

      AcvWave.launchFromShip(amphibOps, zoneStates, ship)

      assert.stub(stubRelease).was.called_with(amphibOps, zone1, zoneStates.ZoneAlpha, ship)
    end)

    it("should return false when there are no operational zones", function()
      local stubRelease = stub(AcvWave, "release")

      local result = AcvWave.launchFromShip(buildAmphibOpsConfig({ zones = {} }), {}, buildLaunchShip())

      assert.is_false(result)
      assert.stub(stubRelease).was_not.called()
    end)

    it("should host the ship back to base and RTB when the ship is empty", function()
      local wasRTB = false
      local ship = buildLaunchShip({ RTB = function(_, force) wasRTB = force end })
      local amphibOps = buildAmphibOpsConfig({ zones = { buildZone({ movement = { baseGUID = "BASE-001" } }) } })
      local zoneStates = buildZoneStates(constants.AMPHIBIOUS_PHASES.COMPLETED)
      stub(AcvWave, "release").returns({ count = 0, isEmpty = true, isPaused = false })
      local stubHost = stub(GameApi, "ScenEdit_HostUnitToParent").returns(true)

      local result = AcvWave.launchFromShip(amphibOps, zoneStates, ship)

      assert.is_true(result)
      assert.is_true(wasRTB)
      assert.stub(stubHost).was.called_with({ HostedUnitNameOrID = ship.guid, SelectedBaseNameOrID = "BASE-001" })
    end)

    it("should not RTB the ship when the wave is paused", function()
      local wasRTB = false
      local ship = buildLaunchShip({ RTB = function() wasRTB = true end })
      local zoneStates = buildZoneStates(constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING)
      stub(AcvWave, "release").returns({ count = 0, isEmpty = false, isPaused = true })
      local stubHost = stub(GameApi, "ScenEdit_HostUnitToParent")

      local result = AcvWave.launchFromShip(buildAmphibOpsConfig(), zoneStates, ship)

      assert.is_true(result)
      assert.is_false(wasRTB)
      assert.stub(stubHost).was_not.called()
    end)
  end)


  describe("hasUnreleasedACV", function()
    local ships = { { guid = "SHIP-001" } }

    ---@param units table<string, table>
    local function stubUnits(units)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid) return units[guid] end)
    end

    it("should return true when a ship in the ACV area still carries ACVs", function()
      local zone = buildZone()
      stubUnits({ ["SHIP-001"] = buildUnit({ inArea = function() return true end }) })

      assert.is_true(AcvWave.hasUnreleasedACV(zone, ships))
    end)

    it("should return false when the ship carries no ZBD or ZTD", function()
      local zone = buildZone()
      local ship = buildUnit({
        inArea = function() return true end,
        cargo = { [1] = { cargo = { { guid = "C-1", dbid = constants.PLATFORMS.PLL05 } } } },
      })
      stubUnits({ ["SHIP-001"] = ship })

      assert.is_false(AcvWave.hasUnreleasedACV(zone, ships))
    end)

    it("should ignore a loaded ship outside the ACV area", function()
      local zone = buildZone()
      stubUnits({ ["SHIP-001"] = buildUnit({ inArea = function() return false end }) })

      assert.is_false(AcvWave.hasUnreleasedACV(zone, ships))
    end)

    it("should ignore a loaded ship that is not an LST or ferry", function()
      local zone = buildZone()
      stubUnits({ ["SHIP-001"] = buildUnit({ dbid = 1, inArea = function() return true end }) })

      assert.is_false(AcvWave.hasUnreleasedACV(zone, ships))
    end)

    it("should skip a unit that no longer exists", function()
      local zone = buildZone()
      stubUnits({})

      assert.is_false(AcvWave.hasUnreleasedACV(zone, ships))
    end)
  end)
end)
