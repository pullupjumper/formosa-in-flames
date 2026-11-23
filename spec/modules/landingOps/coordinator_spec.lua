---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- LandingOps Coordinator Unit Tests
local Coordinator = require("src.modules.landingOps.coordinator")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local ShipMovement = require("src.modules.landingOps.shipMovement")
local AmphibiousLogistics = require("src.modules.landingOps.amphibiousLogistics")
local AcvWave = require("src.modules.landingOps.acvWave")
local ZoneCount = require("src.modules.landingOps.zoneCount")
local AdminOffloading = require("src.modules.landingOps.adminOffloading")
local MineClearing = require("src.modules.landingOps.mineClearing")
local AssaultBoat = require("src.modules.landingOps.assaultBoat")
local Breacher = require("src.modules.landingOps.breacher")
local ObstacleClearing = require("src.modules.landingOps.obstacleClearing")
local HeliWave = require("src.modules.landingOps.heliWave")
local Hovercraft = require("src.modules.landingOps.hovercraft")
local MissileSystem = require("src.modules.missileSystem.init")
local StrikePlanner = require("src.modules.strikePlanner.init")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")
local ZoneStateFixture = require("spec.support.zoneStateFixture")

describe("LandingOps Coordinator", function()
  autoRevert(before_each, after_each)

  ---@type luassert.spy
  local errorStub
  ---@type luassert.spy
  local logStub

  before_each(function()
    logStub = stub(Logger, "log")
    stub(Logger, "warn")
    errorStub = stub(Logger, "error")
  end)

  ---Create an operational zone descriptor
  ---@param overrides? table
  ---@return table
  local function buildZone(overrides)
    local zone = {
      name = "Taoyuan",
      movement = {
        arrivalThreshold = 1,
        holdingAreas = {
          deployLine = { "RP-LST-1", "RP-LST-2" },
          mothership = { "RP-ANC-1", "RP-ANC-2" },
        },
      },
      air = {
        contactThreshold = 2,
        transportHelicopter = { zone = { "RP-AIR-1", "RP-AIR-2" } },
      },
      sags = { { groupName = "SAG Alpha" } },
      landing = { beachheadVehicles = 10, acv = { capacity = { zbd05 = 4, ztd05 = 4 } } },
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

  ---Create a zone state entry
  ---@param overrides? table
  ---@return table
  local function buildZoneState(overrides)
    local zoneState = ZoneStateFixture({
      phase = constants.AMPHIBIOUS_PHASES.MOVING,
      amphibiousAssaultStartTime = nil,
      lastCargoLoadAt = nil,
    })
    if overrides then
      for k, v in pairs(overrides) do
        zoneState[k] = v
      end
    end
    return zoneState
  end

  ---Fill the zone's first ACV wave up to the capacity set by buildZone
  ---@param zoneState table
  local function fillFirstAcvWave(zoneState)
    zoneState.acv.guids = {
      zbd05 = { "ZBD-1", "ZBD-2", "ZBD-3", "ZBD-4" },
      ztd05 = { "ZTD-1", "ZTD-2", "ZTD-3", "ZTD-4" },
    }
  end

  ---Create a global config structure
  ---@param overrides? table
  ---@return table
  local function buildConfig(overrides)
    local config = {
      red = {
        amphibOps = {
          zones = { buildZone() },
          periodSec = 3600,
          acvWave = { lossRatio = 0.3, holdSec = 300, hovercraftWaitSec = 300 },
          heliWave = { cargoReloadSec = 7200 },
        },
        triggers = {
          amphibiousOps = { startTime = "2026-04-03 00:00:00" },
        },
        recon = {
          templates = {
            GJ11_RECON = {
              course = { { latitude = 25.0, longitude = 121.0 } },
              speed = 400,
            },
          },
        },
      },
    }
    if overrides then
      for k, v in pairs(overrides) do
        config[k] = v
      end
    end
    return config
  end

  ---Create a landing operations state slice (amphibOps, recon, ground)
  ---@param overrides? table
  ---@return table
  local function buildLandingState(overrides)
    local landingState = {
      amphibOps = {
        zoneStates = {
          Taoyuan = buildZoneState(),
        },
      },
      recon = {
        queue = {
          {
            type = "satellite",
            reconObjectiveId = "FIXED_SITE_TARGETING",
            endTime = "1970-01-03 15:03:20",
          },
        },
      },
    }
    if overrides then
      for k, v in pairs(overrides) do
        landingState[k] = v
      end
    end
    return landingState
  end

  ---Create a holding-areas query result
  ---@param overrides? table
  ---@return table
  local function buildHoldingResult(overrides)
    local result = {
      units = { { guid = "SHIP-001" }, { guid = "SHIP-002" } },
      isUnitMoving = false,
    }
    if overrides then
      for k, v in pairs(overrides) do
        result[k] = v
      end
    end
    return result
  end

  ---Create a contact list
  ---@param overrides? table
  ---@return table
  local function buildContacts(overrides)
    local contacts = {
      { guid = "CONTACT-001" },
    }
    if overrides then
      for k, v in pairs(overrides) do
        contacts[k] = v
      end
    end
    return contacts
  end

  ---Create a filtered ships list
  ---@param overrides? table
  ---@return table
  local function buildFilteredShips(overrides)
    local ships = {
      { guid = "SHIP-001" },
      { guid = "SHIP-002" },
    }
    if overrides then
      for k, v in pairs(overrides) do
        ships[k] = v
      end
    end
    return ships
  end

  describe("process", function()
    -- Scenario clock readings: before and after the configured start time
    local BEFORE_START, AFTER_START = 0, 4102444800
    local stubMoveToStagingArea
    local stubCurrentTime
    local stubGetUnitsInHoldingAreas
    local stubTransfer
    local stubTransferTransportAircraft
    local stubCountContactsInArea
    local stubScheduleHeliWave, stubUpdateHeliWave
    local stubMoveToLaunchStations
    local stubCountLandedUnits

    ---@param countsByZone table<string, table<string, number>> Landed unit counts keyed by zone name
    local function setLandedCounts(countsByZone)
      stubCountLandedUnits.invokes(function(zone) return countsByZone[zone.name] or {} end)
    end
    local stubUpdateAdminOffloading
    local stubTransferRemainingCargos
    local stubAddReconEntry
    local stubStartMineClearing
    local stubUpdateMineClearing
    local stubPairBoats
    local stubLaunchBoats
    local stubFindLandedLaneIdSet
    local stubBuildCells
    local stubHasClearedLane
    local stubLaunchHovercraft
    local stubGetUnit
    local stubUpdateHovercraft
    local stubHasUnreleasedACV
    local stubUpdateAcvWave
    local stubHasUnlaunchedHovercraft
    local stubHasPendingBoats

    before_each(function()
      stubHasUnreleasedACV = stub(AcvWave, "hasUnreleasedACV").returns(false)
      stubUpdateAcvWave = stub(AcvWave, "update")
      stubHasUnlaunchedHovercraft = stub(Hovercraft, "hasUnlaunchedHovercraft").returns(false)
      stubHasPendingBoats = stub(AssaultBoat, "hasPendingBoats").returns(false)
      stubStartMineClearing = stub(MineClearing, "startMineClearing").returns(true)
      stubUpdateMineClearing = stub(MineClearing, "updateMineClearing").returns(false)
      stubPairBoats = stub(AssaultBoat, "pairBoats").returns(true)
      stub(Breacher, "assignSeats").returns(true)
      stubLaunchBoats = stub(AssaultBoat, "launchBoats")
      stub(AssaultBoat, "updateBoats")
      stubFindLandedLaneIdSet = stub(AssaultBoat, "findLandedLaneIdSet").returns({})
      stubBuildCells = stub(ObstacleClearing, "buildCells").returns(true)
      stubHasClearedLane = stub(ObstacleClearing, "hasClearedLane").returns(false)
      stubLaunchHovercraft = stub(Hovercraft, "launchHovercraft")
      stubUpdateHovercraft = stub(Hovercraft, "updateHovercraft")
      stubGetUnit = stub(GameApi, "ScenEdit_GetUnit").returns({ guid = "ACV" })
      stubMoveToStagingArea = stub(ShipMovement, "moveToHoldingAreas").returns(false)
      stubCurrentTime = stub(GameApi, "ScenEdit_CurrentTime").returns(BEFORE_START)
      stubGetUnitsInHoldingAreas = stub(AmphibiousLogistics, "getUnitsInHoldingAreas")
        .returns(buildHoldingResult({ units = {} }))
      stubTransfer = stub(AmphibiousLogistics, "transfer").returns(true)
      stubTransferTransportAircraft = stub(AmphibiousLogistics, "transferTransportAircraftCargo")
      stubCountContactsInArea = stub(ZoneCount, "countContactsInArea").returns(99)
      stubScheduleHeliWave = stub(HeliWave, "schedule")
      stubUpdateHeliWave = stub(HeliWave, "update")
      stubMoveToLaunchStations = stub(ShipMovement, "moveToLaunchStations").returns(true)
      stubCountLandedUnits = stub(ZoneCount, "countLandedUnits").returns({})
      stubUpdateAdminOffloading = stub(AdminOffloading, "update").returns(false)
      stubTransferRemainingCargos = stub(AmphibiousLogistics, "transferRemainingCargos").returns(true)
      stubAddReconEntry = stub(StrikePlanner, "addReconEntry")
    end)

    it("should move a zone from MOVING to WAITING_ARRIVAL when staging movement completes", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      landingState.amphibOps.calculationResult = { Taoyuan = { name = "Taoyuan", result = {} } }

      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.MOVING
      stubCurrentTime.returns(AFTER_START)
      stubMoveToStagingArea.returns(true)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.WAITING_ARRIVAL, landingState.amphibOps.zoneStates.Taoyuan.phase)
      assert.stub(stubMoveToStagingArea).was.called(1)
      assert.are.same(landingState.amphibOps.calculationResult, stubMoveToStagingArea.calls[1].vals[2])
    end)

    it("should queue the zone's recon template after arrival logistics succeeds", function()
      local config = buildConfig()
      config.red.amphibOps.zones[1].air.reconTemplate = "GJ11_RECON"
      local landingState = buildLandingState()

      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.WAITING_ARRIVAL
      stubGetUnitsInHoldingAreas.returns(buildHoldingResult())

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT, landingState.amphibOps.zoneStates.Taoyuan.phase)
      assert.are.equal(1000, landingState.amphibOps.zoneStates.Taoyuan.amphibiousAssaultStartTime)
      assert.stub(stubTransfer).was.called(1)
      assert.stub(stubAddReconEntry).was.called_with(landingState.recon, config.red.recon.templates.GJ11_RECON)
    end)

    it("should airlift the zone's transport aircraft after arrival logistics succeeds", function()
      local config = buildConfig()
      local transportAircraft = { { guid = "TA-001", name = "Transport 1" } }
      config.red.amphibOps.zones[1].air.transportAircraft = transportAircraft
      local landingState = buildLandingState()

      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.WAITING_ARRIVAL
      stubGetUnitsInHoldingAreas.returns(buildHoldingResult())

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.stub(stubTransferTransportAircraft).was.called_with(transportAircraft)
    end)

    it("should skip transport aircraft transfer and recon when the zone configures neither", function()
      local config = buildConfig()
      local landingState = buildLandingState()

      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.WAITING_ARRIVAL
      stubGetUnitsInHoldingAreas.returns(buildHoldingResult())

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT, landingState.amphibOps.zoneStates.Taoyuan.phase)
      assert.stub(stubTransferTransportAircraft).was_not.called()
      assert.stub(stubAddReconEntry).was_not.called()
    end)

    -- Assault launch starts mine clearing and records the landing start time
    it("should move a zone from WAITING_ASSAULT to MINE_CLEARING when assault launches", function()
      local config = buildConfig()
      local landingState = buildLandingState()

      landingState.amphibOps.zoneStates.Taoyuan = buildZoneState({
        phase = constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT,
        amphibiousAssaultStartTime = 900,
      })
      stubCountContactsInArea.returns(1)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.MINE_CLEARING, landingState.amphibOps.zoneStates.Taoyuan.phase)
      assert.stub(stubStartMineClearing).was.called(1)
      assert.are.equal(1000, landingState.amphibOps.zoneStates.Taoyuan.lastCargoLoadAt)
      assert.stub(stubMoveToLaunchStations).was_not.called()
    end)

    -- Missing lane reference points keep the zone waiting
    it("should stay in WAITING_ASSAULT when mine clearing cannot start", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan = buildZoneState({
        phase = constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT,
        amphibiousAssaultStartTime = 900,
      })
      stubCountContactsInArea.returns(1)
      stubStartMineClearing.returns(false)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.WAITING_ASSAULT, landingState.amphibOps.zoneStates.Taoyuan.phase)
      assert.is_nil(landingState.amphibOps.zoneStates.Taoyuan.lastCargoLoadAt)
    end)

    it("should keep MINE_CLEARING and LSTs anchored while sweepers are working", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.MINE_CLEARING

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.MINE_CLEARING, landingState.amphibOps.zoneStates.Taoyuan.phase)
      assert.stub(stubMoveToLaunchStations).was_not.called()
    end)

    it("should advance MINE_CLEARING through ASSAULT_LANDING as each step completes", function()
      local config = buildConfig()
      stubHasUnreleasedACV.returns(true)
      local landingState = buildLandingState()
      local zoneState = landingState.amphibOps.zoneStates.Taoyuan
      zoneState.phase = constants.AMPHIBIOUS_PHASES.MINE_CLEARING
      fillFirstAcvWave(zoneState)
      stubUpdateMineClearing.returns(true)
      stubFindLandedLaneIdSet.returns({ ["W1-B1"] = true })
      stubHasClearedLane.returns(true)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING, zoneState.phase)
      assert.stub(stubPairBoats).was.called(1)
      assert.stub(stubMoveToLaunchStations).was.called(1)
      assert.stub(stubLaunchBoats).was.called(1)
      assert.stub(stubBuildCells).was.called(1)
      assert.stub(stubLaunchHovercraft).was.called(1)
      assert.stub(stubScheduleHeliWave).was.called(1)
    end)

    ---@return string[]
    local function phaseLines()
      local lines = {}
      for _, call in ipairs(logStub.calls) do
        local text = call.vals[2]
        if type(text) == "string" and text:find("scope=phase", 1, true) then
          table.insert(lines, text)
        end
      end
      return lines
    end

    it("should log one phase line per hop when a tick crosses several phases", function()
      local config = buildConfig()
      stubHasUnreleasedACV.returns(true)
      local landingState = buildLandingState()
      local zoneState = landingState.amphibOps.zoneStates.Taoyuan
      zoneState.phase = constants.AMPHIBIOUS_PHASES.MINE_CLEARING
      fillFirstAcvWave(zoneState)
      stubUpdateMineClearing.returns(true)
      stubFindLandedLaneIdSet.returns({ ["W1-B1"] = true })
      stubHasClearedLane.returns(true)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      local lines = phaseLines()
      assert.are.equal(3, #lines)
      for _, field in ipairs({ "zone=Taoyuan", "from=MINE_CLEARING", "to=BOAT_ASSAULT", 'time="1970-01-01 00:16:40"' }) do
        assert.truthy(lines[1]:find(field, 1, true))
      end
      assert.truthy(lines[2]:find("from=BOAT_ASSAULT", 1, true) and lines[2]:find("to=OBSTACLE_CLEARING", 1, true))
      assert.truthy(lines[3]:find("from=OBSTACLE_CLEARING", 1, true) and lines[3]:find("to=ASSAULT_LANDING", 1, true))
    end)

    it("should log no phase line when the phase stays", function()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.MOVING
      stubCurrentTime.returns(AFTER_START)

      Coordinator.process(buildConfig(), landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(0, #phaseLines())
    end)

    it("should update the helicopter waves of every zone each tick", function()
      local config = buildConfig()
      local landingState = buildLandingState()

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.stub(stubUpdateHeliWave).was.called(#config.red.amphibOps.zones)
    end)

    it("should release ACVs with the zone tick params once the zone reaches ASSAULT_LANDING", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      local zoneState = landingState.amphibOps.zoneStates.Taoyuan
      zoneState.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
      local ships = buildFilteredShips()

      Coordinator.process(config, landingState, { contacts = buildContacts(), currentTime = 1000, filteredShips = ships })

      assert.stub(stubUpdateAcvWave).was.called_with(match.is_ref(config.red.amphibOps),
        match.is_ref(config.red.amphibOps.zones[1]), match.is_ref(zoneState), { ships = ships, currentTime = 1000 })
    end)

    it("should not release ACVs before the zone reaches ASSAULT_LANDING", function()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT

      Coordinator.process(buildConfig(), landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.stub(stubUpdateAcvWave).was_not.called()
    end)

    -- Hovercraft wait for the first ACV wave, but are still updated
    it("should not launch hovercraft before the first ACV wave is full", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.stub(stubLaunchHovercraft).was_not.called()
      assert.stub(stubUpdateHovercraft).was.called(1)
    end)

    it("should launch hovercraft once the first ACV wave is full", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      local zoneState = landingState.amphibOps.zoneStates.Taoyuan
      zoneState.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
      fillFirstAcvWave(zoneState)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.stub(stubLaunchHovercraft).was.called(1)
    end)

    it("should hold hovercraft when a first-wave ACV is lost", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      local zoneState = landingState.amphibOps.zoneStates.Taoyuan
      zoneState.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
      fillFirstAcvWave(zoneState)
      stubGetUnit.on_call_with("ZBD-1").returns(nil)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.stub(stubLaunchHovercraft).was_not.called()
    end)

    it("should launch hovercraft when the first ACV wave times out before it is full", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      local zoneState = landingState.amphibOps.zoneStates.Taoyuan
      zoneState.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
      zoneState.acv.waitStartedAt = 1000 - config.red.amphibOps.acvWave.hovercraftWaitSec

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.stub(stubLaunchHovercraft).was.called(1)
    end)

    it("should keep BOAT_ASSAULT while no boat is ashore", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT, landingState.amphibOps.zoneStates.Taoyuan.phase)
      assert.stub(stubLaunchBoats).was.called(1)
      assert.stub(stubLaunchHovercraft).was_not.called()
    end)

    it("should start obstacle clearing once one boat is ashore while the others are still under way", function()
      local landingState = buildLandingState()
      local zoneState = landingState.amphibOps.zoneStates.Taoyuan
      zoneState.phase = constants.AMPHIBIOUS_PHASES.BOAT_ASSAULT
      stubFindLandedLaneIdSet.returns({ ["W1-B1"] = true })

      Coordinator.process(buildConfig(), landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING, zoneState.phase)
      assert.stub(stubLaunchHovercraft).was_not.called()
    end)

    it("should hold OBSTACLE_CLEARING until one lane is through its obstacles", function()
      local landingState = buildLandingState()
      stubHasUnreleasedACV.returns(true)
      local zoneState = landingState.amphibOps.zoneStates.Taoyuan
      zoneState.phase = constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING

      Coordinator.process(buildConfig(), landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.OBSTACLE_CLEARING, zoneState.phase)
      assert.stub(stubLaunchBoats).was.called(1)

      stubHasClearedLane.returns(true)
      Coordinator.process(buildConfig(), landingState,
        { contacts = buildContacts(), currentTime = 1300, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING, zoneState.phase)
    end)

    it("should keep launching late boats after the zone reached ASSAULT_LANDING", function()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING

      Coordinator.process(buildConfig(), landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.stub(stubLaunchBoats).was.called(1)
    end)

    it("should move ASSAULT_LANDING to WAITING_ADMIN_OFFLOADING and run admin offloading when beachhead exists", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      local filteredShips = buildFilteredShips()

      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
      setLandedCounts({
        Taoyuan = {
          ["ZBD-05"] = 6,
          ["ZTD-05"] = 4,
        },
      })

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = filteredShips })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING,
        landingState.amphibOps.zoneStates.Taoyuan.phase)
      local args = stubUpdateAdminOffloading.calls[1].vals
      assert.are.same(config.red.amphibOps, args[1])
      assert.are.same(config.red.amphibOps.zones[1], args[2])
      assert.are.equal(constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING, args[3].phase)
      assert.are.same({ ships = filteredShips, currentTime = 1000 }, args[4])
      assert.stub(stubUpdateHovercraft).was.called(1)
    end)

    it("should keep running admin offloading every tick until it halts", function()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING

      for _ = 1, 3 do
        Coordinator.process(buildConfig(), landingState,
          { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })
      end

      assert.are.equal(constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING,
        landingState.amphibOps.zoneStates.Taoyuan.phase)
      assert.stub(stubUpdateAdminOffloading).was.called(3)
    end)

    it("should move WAITING_ADMIN_OFFLOADING to COMPLETED when admin offloading halts", function()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING
      stubUpdateAdminOffloading.returns(true)

      Coordinator.process(buildConfig(), landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.COMPLETED, landingState.amphibOps.zoneStates.Taoyuan.phase)
    end)

    for name, getStub in pairs({
      ACVs = function() return stubHasUnreleasedACV end,
      hovercraft = function() return stubHasUnlaunchedHovercraft end,
      boats = function() return stubHasPendingBoats end,
    }) do
      it("should hold admin offloading while the deploy line still has unreleased " .. name, function()
        local config = buildConfig()
        local landingState = buildLandingState()
        landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING
        getStub().returns(true)

        Coordinator.process(config, landingState,
          { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

        assert.are.equal(constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING,
          landingState.amphibOps.zoneStates.Taoyuan.phase)
        assert.stub(stubUpdateAdminOffloading).was_not.called()
      end)
    end

    it("should use the zone's own beachhead size", function()
      local config = buildConfig()
      config.red.amphibOps.zones = { buildZone({ landing = { beachheadVehicles = 5 } }) }
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
      setLandedCounts({ Taoyuan = { ["ZBD-05"] = 3, ["ZTD-05"] = 2 } })

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING, landingState.amphibOps.zoneStates.Taoyuan.phase)
    end)

    it("should stay in ASSAULT_LANDING below the zone's beachhead size", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
      setLandedCounts({ Taoyuan = { ["ZBD-05"] = 6, ["ZTD-05"] = 3 } })
      stubHasUnreleasedACV.returns(true)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING, landingState.amphibOps.zoneStates.Taoyuan.phase)
      assert.stub(stubUpdateAdminOffloading).was_not.called()
    end)

    it("should move ASSAULT_LANDING to WAITING_ADMIN_OFFLOADING below the beachhead size once no ship holds ACVs", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
      setLandedCounts({ Taoyuan = { ["ZBD-05"] = 2, ["ZTD-05"] = 1 } })
      stubHasUnreleasedACV.returns(false)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.WAITING_ADMIN_OFFLOADING,
        landingState.amphibOps.zoneStates.Taoyuan.phase)
    end)

    it("should count no landed vehicles when the zone has no unit statistics", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
      setLandedCounts({})
      stubHasUnreleasedACV.returns(true)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING, landingState.amphibOps.zoneStates.Taoyuan.phase)
    end)

    it("should ignore vehicles landed in another zone", function()
      local config = buildConfig()
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan.phase = constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING
      setLandedCounts({ Sishu = { ["ZBD-05"] = 50, ["ZTD-05"] = 50 } })
      stubHasUnreleasedACV.returns(true)

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

      assert.are.equal(constants.AMPHIBIOUS_PHASES.ASSAULT_LANDING, landingState.amphibOps.zoneStates.Taoyuan.phase)
    end)

    it("should transfer remaining cargos when airlanding mission has reached the two-hour threshold", function()
      local config = buildConfig()
      local landingState = buildLandingState()

      landingState.amphibOps.zoneStates.Taoyuan = buildZoneState({
        phase = constants.AMPHIBIOUS_PHASES.COMPLETED,
        lastCargoLoadAt = 100,
      })

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 7300, filteredShips = buildFilteredShips() })

      assert.are.equal(7300, landingState.amphibOps.zoneStates.Taoyuan.lastCargoLoadAt)
      assert.stub(stubTransferRemainingCargos).was.called(1)
    end)

    it("should refill the transport aircraft along with the remaining cargos", function()
      local config = buildConfig()
      local transportAircraft = { guid = "TA-001", name = "Transport 1" }
      config.red.amphibOps.zones[1].air.transportAircraft = transportAircraft
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan = buildZoneState({
        phase = constants.AMPHIBIOUS_PHASES.COMPLETED,
        lastCargoLoadAt = 100,
      })

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 7300, filteredShips = buildFilteredShips() })

      assert.stub(stubTransferTransportAircraft).was.called_with(transportAircraft)
    end)

    it("should not refill the transport aircraft before the transfer interval has passed", function()
      local config = buildConfig()
      config.red.amphibOps.zones[1].air.transportAircraft = { guid = "TA-001" }
      local landingState = buildLandingState()
      landingState.amphibOps.zoneStates.Taoyuan = buildZoneState({
        phase = constants.AMPHIBIOUS_PHASES.COMPLETED,
        lastCargoLoadAt = 100,
      })

      Coordinator.process(config, landingState,
        { contacts = buildContacts(), currentTime = 200, filteredShips = buildFilteredShips() })

      assert.stub(stubTransferTransportAircraft).was_not.called()
    end)

    -- Zone phases below stay put under the default stubs (not past start time, no arrivals,
    -- enemy contacts above threshold, no beachhead), so only the gate changes state.
    describe("fire support gate", function()
      ---@param totalPercentage number
      ---@return SBJ__AmmoInventoryResult
      local function buildReport(totalPercentage)
        return {
          launcher   = { current = 0, max = 0, percentage = 0 },
          transloader = { current = 0, max = 0, percentage = 0 },
          canisterStock = { current = 0, max = 0, percentage = 0 },
          total    = { current = 0, max = 0, percentage = totalPercentage },
        }
      end

      ---@param overrides? table
      local function buildGateConfig(overrides)
        local config = buildConfig()
        config.red.amphibOps.fireSupport = { srbmHoldAmmoPct = 50 }
        if overrides then
          for k, v in pairs(overrides) do config.red.amphibOps[k] = v end
        end
        return config
      end

      ---@param overrides? table
      local function buildGateLandingState(overrides)
        local landingState = buildLandingState()
        landingState.ground = { srbm = { launchers = {}, transloaders = {}, canisterStocks = {} } }
        if overrides then
          for k, v in pairs(overrides) do landingState.amphibOps[k] = v end
        end
        return landingState
      end

      it("should set fireSupportOnHold true when ammo below threshold and zones not all arrived", function()
        local config = buildGateConfig()
        local landingState = buildGateLandingState()
        landingState.amphibOps.zoneStates.Taoyuan = buildZoneState({ phase = constants.AMPHIBIOUS_PHASES.MOVING })
        local inventoryStub = stub(MissileSystem, "getAmmoInventory").returns(buildReport(40))

        Coordinator.process(config, landingState,
          { contacts = buildContacts(), currentTime = 1000, filteredShips = buildFilteredShips() })

        assert.is_true(landingState.amphibOps.fireSupportOnHold)
        assert.stub(inventoryStub).was.called_with(
          config, landingState.ground, constants.SIDES.RED, constants.MISSILE_SYSTEM_TYPES.SRBM
        )
      end)
    end)
  end)
end)
