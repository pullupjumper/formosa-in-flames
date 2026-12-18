---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field, missing-fields
-- Recon Unit Tests
local Recon = require("src.modules.strikePlanner.recon")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local Utils = require("src.utils.utils")
local Logger = require("src.utils.logger")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

describe("Recon", function()
  autoRevert(before_each, after_each)

  ---@type luassert.spy
  local logStub
  ---@type luassert.spy
  local errorStub
  before_each(function()
    logStub = stub(Logger, "log")
    errorStub = stub(Logger, "error")
  end)

  -- ============================================================================
  -- Shared mock data builders
  -- ============================================================================

  ---Create a mock CMO unit
  ---@param overrides? table
  ---@return table
  local function makeUnit(overrides)
    local unit = {
      guid = "UNIT-001",
      name = "BZK-005 #1",
      dbid = constants.PLATFORMS.BZK005,
      readytime_v = 0,
      course = {},
      condition = "Airborne",
      latitude = 25.0,
      longitude = 121.0,
      Launch = function() end,
      RTB = function() end,
    }
    if overrides then
      for k, v in pairs(overrides) do unit[k] = v end
    end
    return unit
  end

  ---Create a mock base unit with embarked aircraft
  ---@param overrides? table
  ---@return table
  local function makeBase(overrides)
    local base = {
      guid = "BASE-001",
      name = "Liuan AB",
      embarkedUnits = {
        Aircraft = { "UAV-001", "UAV-002", "UAV-003" },
        Boats = {},
      },
    }
    if overrides then
      for k, v in pairs(overrides) do base[k] = v end
    end
    return base
  end

  ---Create a UAV reconnaissance queue entry
  ---@param overrides? table
  ---@return table
  local function makeUAVEntry(overrides)
    local entry = {
      type = "UAV",
      baseGUID = "BASE-001",
      unitDBID = constants.PLATFORMS.BZK005,
      course = { { latitude = 24.5, longitude = 120.5 } },
      speed = 200,
      takeoffTime = "2026-02-14 06:00:00",
      endTime = "2026-02-14 08:00:00",
      hasLaunched = false,
      isFinished = false,
    }
    if overrides then
      for k, v in pairs(overrides) do entry[k] = v end
    end
    return entry
  end

  ---Create a satellite reconnaissance queue entry
  ---@param overrides? table
  ---@return table
  local function makeSatelliteEntry(overrides)
    local entry = {
      type = "satellite",
      reconObjectiveId = "FIXED_SITE_TARGETING",
      endTime = "2026-02-14 08:00:00",
      isFinished = false,
    }
    if overrides then
      for k, v in pairs(overrides) do entry[k] = v end
    end
    return entry
  end

  ---Create a SIGINT reconnaissance queue entry
  ---@param overrides? table
  ---@return table
  local function makeSIGINTEntry(overrides)
    local entry = {
      type = "SIGINT",
      reconObjectiveId = "C2_EMITTER_TARGETING",
      endTime = "2026-02-14 08:00:00",
      isFinished = false,
    }
    if overrides then
      for k, v in pairs(overrides) do entry[k] = v end
    end
    return entry
  end

  ---Create a minimal reconState
  ---@param queue? table[]
  ---@param overrides? table
  ---@return table
  local function makeReconState(queue, overrides)
    local ctx = { queue = queue or {}, frontlineRedirected = false }
    if overrides then
      for k, v in pairs(overrides) do ctx[k] = v end
    end
    return ctx
  end

  ---Find a Logger.log call matching the given tag and message pattern
  ---@param logTag string Module name tag to match
  ---@param pattern string Lua pattern to search for in the message
  ---@return boolean # Whether a matching call was found
  local function hasLogCall(logTag, pattern)
    for _, call in ipairs(logStub.calls) do
      if call.vals[1] == logTag and string.find(call.vals[2], pattern) then
        return true
      end
    end
    return false
  end

  ---Find a Logger.error call matching the given pattern
  ---@param pattern string Lua pattern to search for in the message
  ---@return boolean # Whether a matching call was found
  local function hasErrorCall(pattern)
    for _, call in ipairs(errorStub.calls) do
      if string.find(call.vals[1], pattern) then
        return true
      end
    end
    return false
  end

  -- ============================================================================
  -- launchWZ8
  -- ============================================================================

  describe("launchWZ8", function()
    local h6n
    local entry
    local reconState
    local wz8Course = constants.COURSES.WZ8

    before_each(function()
      h6n = makeUnit({
        guid = "H6N-001",
        name = "H-6N #1",
        latitude = 26.0,
        longitude = 119.0,
      })
      entry = { type = "UAV", unitGUID = "H6N-001", isFinished = false }
      reconState = { queue = { entry } }
    end)

    it("should create WZ-8, add sensor, set EMCON, and RTB the H-6N", function()
      local wz8 = makeUnit({ guid = "WZ8-001", name = "WZ-8" })

      local addUnitStub = stub(GameApi, "ScenEdit_AddUnit").returns(wz8)
      local updateUnitStub = stub(GameApi, "ScenEdit_UpdateUnit").returns(wz8)
      local setUnitStub = stub(GameApi, "ScenEdit_SetUnit")
      local setEMCONStub = stub(GameApi, "ScenEdit_SetEMCON").returns(true)
      local rtbSpy = spy.on(h6n, "RTB")

      local result = Recon.launchWZ8(reconState, h6n)

      assert.is_not_nil(result)
      assert.are.equal("WZ8-001", result.guid)
      assert.are.same(wz8Course, result.course)
      assert.spy(rtbSpy).was.called_with(h6n, true)

      local addCall = addUnitStub.calls[1].vals[1]
      assert.are.equal("China", addCall.side)
      assert.are.equal(constants.PLATFORMS.WZ8, addCall.dbid)
      assert.are.equal(constants.LOADOUTS.WZ8_RECON, addCall.loadoutid)
      assert.are.equal(26.0, addCall.latitude)
      assert.are.equal(119.0, addCall.longitude)

      local updateCall = updateUnitStub.calls[1].vals[1]
      assert.are.equal("WZ8-001", updateCall.guid)
      assert.are.equal("add_sensor", updateCall.mode)
      assert.are.equal(constants.SENSORS.WZ8_RADAR, updateCall.dbid)

      local setCall = setUnitStub.calls[1].vals[1]
      assert.are.equal("WZ8-001", setCall.guid)
      assert.are.equal(constants.BASES.LONGTIAN_AAB, setCall.base)

      assert.stub(setEMCONStub).was.called_with("Unit", "WZ8-001", "Radar=Active")
      assert.is_true(hasLogCall("recon", "action=launch_wz8"))
      assert.is_true(hasLogCall("recon", "guid=WZ8%-001"))
      assert.is_true(hasLogCall("recon", "carrierGuid=H6N%-001"))
      assert.is_true(hasLogCall("recon", "scope=launchWZ8"))
    end)

    it("should delete the WZ-8 and leave the H-6N alone when add_sensor fails", function()
      local wz8 = makeUnit({ guid = "WZ8-001" })
      stub(GameApi, "ScenEdit_AddUnit").returns(wz8)
      stub(GameApi, "ScenEdit_UpdateUnit").returns(nil)
      local deleteUnitStub = stub(GameApi, "ScenEdit_DeleteUnit")
      local rtbSpy = spy.on(h6n, "RTB")

      local result = Recon.launchWZ8(reconState, h6n)

      assert.is_nil(result)
      assert.stub(deleteUnitStub).was.called_with({ guid = "WZ8-001" })
      -- The H-6N keeps its own course; nothing was handed off to it
      assert.spy(rtbSpy).was_not.called()
      assert.is_true(hasErrorCall("reason=add_sensor_failed"))
    end)

    it("should delete the WZ-8 when SetEMCON fails", function()
      local wz8 = makeUnit({ guid = "WZ8-001" })
      stub(GameApi, "ScenEdit_AddUnit").returns(wz8)
      stub(GameApi, "ScenEdit_UpdateUnit").returns(wz8)
      stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "ScenEdit_SetEMCON").returns(nil)
      local deleteUnitStub = stub(GameApi, "ScenEdit_DeleteUnit")
      local rtbSpy = spy.on(h6n, "RTB")

      local result = Recon.launchWZ8(reconState, h6n)

      assert.is_nil(result)
      assert.stub(deleteUnitStub).was.called_with({ guid = "WZ8-001" })
      assert.spy(rtbSpy).was_not.called()
      assert.is_true(hasErrorCall("reason=set_emcon_failed"))
    end)

    it("should not attempt deletion when AddUnit fails", function()
      stub(GameApi, "ScenEdit_AddUnit").returns(nil)
      local deleteUnitStub = stub(GameApi, "ScenEdit_DeleteUnit")

      local result = Recon.launchWZ8(reconState, h6n)

      assert.is_nil(result)
      assert.stub(deleteUnitStub).was_not.called()
    end)

    it("should hand the entry over to the launched WZ-8", function()
      local wz8 = makeUnit({ guid = "WZ8-001" })
      stub(GameApi, "ScenEdit_AddUnit").returns(wz8)
      stub(GameApi, "ScenEdit_UpdateUnit").returns(wz8)
      stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "ScenEdit_SetEMCON").returns(true)

      Recon.launchWZ8(reconState, h6n)

      assert.are.equal("WZ8-001", entry.unitGUID)
    end)

    it("should keep the entry on the H-6N when the launch fails", function()
      stub(GameApi, "ScenEdit_AddUnit").returns(nil)

      Recon.launchWZ8(reconState, h6n)

      assert.are.equal("H6N-001", entry.unitGUID)
    end)

    it("should not create a WZ-8 when no entry is flying the H-6N", function()
      local addUnitStub = stub(GameApi, "ScenEdit_AddUnit")
      entry.unitGUID = "OTHER-001"

      local result = Recon.launchWZ8(reconState, h6n)

      assert.is_nil(result)
      assert.stub(addUnitStub).was_not.called()
    end)

    it("should skip a settled entry and launch only for the active one", function()
      local wz8 = makeUnit({ guid = "WZ8-001" })
      local addUnitStub = stub(GameApi, "ScenEdit_AddUnit").returns(wz8)
      stub(GameApi, "ScenEdit_UpdateUnit").returns(wz8)
      stub(GameApi, "ScenEdit_SetUnit")
      stub(GameApi, "ScenEdit_SetEMCON").returns(true)
      local settledEntry = { type = "UAV", unitGUID = "H6N-001", isFinished = true }
      reconState.queue = { settledEntry, entry }

      Recon.launchWZ8(reconState, h6n)

      assert.stub(addUnitStub).was.called(1)
      assert.are.equal("H6N-001", settledEntry.unitGUID)
      assert.are.equal("WZ8-001", entry.unitGUID)
    end)
  end)

  -- ============================================================================
  -- processQueue
  -- ============================================================================

  describe("processQueue", function()
    before_each(function()
      -- 2026-02-14 08:00:00 UTC
      stub(GameApi, "ScenEdit_CurrentTime").returns(1771056000)
    end)

    -- ========================================================================
    -- UAV Phase 1: Launch
    -- ========================================================================

    it("should launch UAV when takeoff time has been reached", function()
      local uav = makeUnit({ guid = "UAV-001" })
      local base = makeBase({ embarkedUnits = { Aircraft = { "UAV-001" } } })
      local entry = makeUAVEntry({ templateId = "BZK005_RECON_1" })

      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "BASE-001" then return base end
        if guid == "UAV-001" then return uav end
        return nil
      end)
      stub(GameApi, "ScenEdit_SetDoctrine")

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.is_true(entry.hasLaunched)
      assert.are.equal("UAV-001", entry.unitGUID)
      assert.is_true(hasLogCall("recon", 'time="2026%-02%-14 08:00:00"'))
      assert.is_true(hasLogCall("recon", "guid=UAV%-001"))
      assert.is_true(hasLogCall("recon", 'endTime="2026%-02%-14 08:00:00"'))
      assert.is_true(hasLogCall("recon", "template=BZK005_RECON_1"))
    end)

    it("should not launch UAV before takeoff time", function()
      local entry = makeUAVEntry()

      stub(GameUtils, "isAfterStartTime").returns(false)

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.is_false(entry.hasLaunched)
      assert.is_nil(entry.unitGUID)
    end)

    it("should report launch failure when no aircraft can be launched", function()
      local base = makeBase({ embarkedUnits = { Aircraft = {} } })
      local entry = makeUAVEntry()

      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetUnit").returns(base)

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.is_false(entry.hasLaunched)
      assert.is_nil(entry.unitGUID)
      assert.is_true(hasErrorCall("reason=launch_failed"))
    end)

    it("should not launch an aircraft whose readytime has not elapsed", function()
      local uav = makeUnit({ guid = "UAV-001", readytime_v = 900 })
      local base = makeBase({ embarkedUnits = { Aircraft = { "UAV-001" } } })
      local entry = makeUAVEntry()

      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "BASE-001" then return base end
        if guid == "UAV-001" then return uav end
        return nil
      end)
      stub(GameApi, "ScenEdit_SetDoctrine")
      local launchSpy = spy.on(uav, "Launch")

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.spy(launchSpy).was_not.called()
      assert.is_false(entry.hasLaunched)
      assert.is_true(hasErrorCall("reason=launch_failed"))
    end)

    it("should launch a single aircraft when the base has more", function()
      local aircraft = {
        ["UAV-001"] = makeUnit({ guid = "UAV-001" }),
        ["UAV-002"] = makeUnit({ guid = "UAV-002" }),
        ["UAV-003"] = makeUnit({ guid = "UAV-003" }),
      }
      local base = makeBase()
      local entry = makeUAVEntry()

      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "BASE-001" then return base end
        return aircraft[guid]
      end)
      stub(GameApi, "ScenEdit_SetDoctrine")
      local launchSpies = {
        ["UAV-001"] = spy.on(aircraft["UAV-001"], "Launch"),
        ["UAV-002"] = spy.on(aircraft["UAV-002"], "Launch"),
        ["UAV-003"] = spy.on(aircraft["UAV-003"], "Launch"),
      }

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.spy(launchSpies["UAV-001"]).was.called(1)
      assert.spy(launchSpies["UAV-002"]).was_not.called()
      assert.spy(launchSpies["UAV-003"]).was_not.called()
      assert.are.equal("UAV-001", entry.unitGUID)
    end)

    -- Boundary: the base lookup is delegated wholesale to the GameApi wrapper, which already
    -- falls back from GUID to name against constants.SIDES.RED. Retrying here would only
    -- double the failed calls and their error tracebacks.
    it("should look the base up exactly once and not retry per side", function()
      local uav = makeUnit({ guid = "UAV-001" })
      local base = makeBase({ embarkedUnits = { Aircraft = { "UAV-001" } } })
      local entry = makeUAVEntry()

      stub(GameUtils, "isAfterStartTime").returns(true)
      local getUnitStub = stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "BASE-001" then return base end
        if guid == "UAV-001" then return uav end
        return nil
      end)
      stub(GameApi, "ScenEdit_SetDoctrine")

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.is_true(entry.hasLaunched)
      assert.are.equal("UAV-001", entry.unitGUID)

      local baseLookups = 0
      for _, call in ipairs(getUnitStub.calls) do
        if call.vals[1] == "BASE-001" then baseLookups = baseLookups + 1 end
      end
      assert.are.equal(1, baseLookups)
    end)

    it("should report launch failure when the base cannot be resolved", function()
      local entry = makeUAVEntry()

      stub(GameUtils, "isAfterStartTime").returns(true)
      local getUnitStub = stub(GameApi, "ScenEdit_GetUnit").returns(nil)

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.is_false(entry.hasLaunched)
      assert.is_true(hasErrorCall("reason=launch_failed"))
      assert.stub(getUnitStub).was.called(1)
    end)

    -- ========================================================================
    -- UAV Phase 2: In-flight monitoring
    -- ========================================================================

    it("should report launch failure when the base exposes no embarkedUnits", function()
      local base = makeBase()
      -- embarkedUnits=nil cannot travel through the overrides table, so clear it explicitly
      base.embarkedUnits = nil
      local entry = makeUAVEntry()

      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetUnit").returns(base)

      local reconState = makeReconState({ entry })
      assert.has_no.Error(function()
        Recon.processQueue({}, reconState)
      end)

      assert.is_false(entry.hasLaunched)
      assert.is_true(hasErrorCall("reason=launch_failed"))
    end)

    it("should report launch failure when the base has no bucket for the unit type", function()
      local base = makeBase()
      base.embarkedUnits = { Boats = {} }
      local entry = makeUAVEntry()

      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetUnit").returns(base)

      local reconState = makeReconState({ entry })
      assert.has_no.Error(function()
        Recon.processQueue({}, reconState)
      end)

      assert.is_false(entry.hasLaunched)
      assert.is_true(hasErrorCall("reason=launch_failed"))
    end)

    it("should continue monitoring when UAV is still flying course", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      local uav = makeUnit({ guid = "UAV-001", course = { { latitude = 24.5 } } })

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(false)

      local reconState = makeReconState({ entry })
      local completed = Recon.processQueue({}, reconState)

      -- Phase 2b is the only path emitting this reason, so the log identifies it
      assert.is_true(hasLogCall("recon", "reason=course_not_completed"))
      assert.is_false(entry.isFinished)
      assert.are.same({}, completed)
    end)

    it("should log and wait when course complete but endTime not reached", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      local uav = makeUnit({ guid = "UAV-001", course = {} })

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(false)

      local reconState = makeReconState({ entry })
      local completed = Recon.processQueue({}, reconState)

      -- Phase 2c is the only UAV path emitting this state, so the log identifies it
      assert.is_true(hasLogCall("recon", "state=waiting_end_time"))
      -- Waiting only: the mission must not settle before endTime
      assert.is_false(entry.isFinished)
      assert.are.same({}, completed)
    end)

    it("should settle a finished course before endTime when debug skips endTime", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      local uav = makeUnit({ guid = "UAV-001", course = {} })

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(false)

      local reconConfig = { debug = { enabled = true, skipEndTime = true } }
      local completed = Recon.processQueue(reconConfig, makeReconState({ entry }))

      assert.is_true(entry.isFinished)
      assert.are.same({ entry }, completed)
    end)

    it("should wait for endTime when debug is off even if skipEndTime is set", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      local uav = makeUnit({ guid = "UAV-001", course = {} })

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(false)

      local reconConfig = { debug = { enabled = false, skipEndTime = true } }
      local completed = Recon.processQueue(reconConfig, makeReconState({ entry }))

      assert.is_false(entry.isFinished)
      assert.are.same({}, completed)
    end)

    -- ========================================================================
    -- UAV destroyed scenarios
    -- ========================================================================

    it("should mark mission as failed when UAV destroyed before endTime", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })

      -- GetUnit returns nil (destroyed), isAfterStartTime returns false (before endTime)
      stub(GameApi, "ScenEdit_GetUnit").returns(nil)
      stub(GameUtils, "isAfterStartTime").returns(false)

      local reconState = makeReconState({ entry })
      local completed = Recon.processQueue({}, reconState)

      -- Phase 3a is the only path emitting this reason, so the error log identifies it
      assert.is_true(hasErrorCall("reason=destroyed_before_end_time"))
      assert.is_true(entry.isFinished)
      -- No dynamic operations scheduled, and the flag stays clear so a later
      -- success on a re-tracked entry can still schedule
      assert.are.same({}, completed)
      assert.is_falsy(entry.hasScheduledOperations)
    end)

    it("should mark mission as successful when UAV destroyed after endTime", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })

      stub(GameApi, "ScenEdit_GetUnit").returns(nil)
      stub(GameUtils, "isAfterStartTime").returns(true)

      local reconState = makeReconState({ entry })
      local completed = Recon.processQueue({}, reconState)

      assert.is_true(hasLogCall("recon", "reason=end_time_reached"))
      assert.is_true(entry.isFinished)
      assert.are.same({ entry }, completed)
    end)

    -- ========================================================================
    -- UAV mission completion (normal mode)
    -- ========================================================================

    it("should finish mission successfully when course and endTime completed", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      local uav = makeUnit({ guid = "UAV-001", course = {} })

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(true)

      local reconState = makeReconState({ entry })
      local completed = Recon.processQueue({}, reconState)

      assert.is_true(hasLogCall("recon", "action=complete_mission"))
      assert.is_true(entry.isFinished)
      assert.are.same({ entry }, completed)
    end)

    -- ========================================================================
    -- UAV tracking mode
    -- ========================================================================

    it("should update course when tracking target successfully", function()
      local entry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-001",
        isTracking = true,
        trackingTargetGUID = "CONTACT-001",
        speed = 300,
      })
      local uav = makeUnit({ guid = "UAV-001", course = {} })
      local target = { guid = "CONTACT-001", latitude = 23.0, longitude = 119.0 }

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetContact").returns(target)

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.are.same({
        latitude = 23.0,
        longitude = 119.0,
        desiredSpeed = 300,
        presetThrottle = "Military",
      }, uav.course[1])
      assert.is_false(entry.isFinished)
    end)

    -- Positive: WZ8_RECON_ISLAND launches an H-6N but shadows with the WZ-8 it releases,
    -- so the tracking airframe's speed must win over the one used for flight-time estimation
    it("should prefer trackingSpeed over speed when shadowing a contact", function()
      local entry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-001",
        isTracking = true,
        trackingTargetGUID = "CONTACT-001",
        speed = 450,
        trackingSpeed = 3300,
      })
      local uav = makeUnit({ guid = "UAV-001", course = {} })
      local target = { guid = "CONTACT-001", latitude = 23.0, longitude = 119.0 }

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetContact").returns(target)

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.are.equal(3300, uav.course[1].desiredSpeed)
      assert.is_false(entry.isFinished)
    end)

    it("should track on trackingSpeed alone when speed is unset", function()
      local entry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-001",
        isTracking = true,
        trackingTargetGUID = "CONTACT-001",
        trackingSpeed = 3300,
      })
      -- speed=nil cannot travel through the overrides table, so clear it explicitly
      entry.speed = nil
      local uav = makeUnit({ guid = "UAV-001", course = {} })
      local target = { guid = "CONTACT-001", latitude = 23.0, longitude = 119.0 }

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetContact").returns(target)

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.are.equal(3300, uav.course[1].desiredSpeed)
      assert.is_false(hasErrorCall("reason=speed_not_configured"))
    end)

    it("should finish mission when tracking target is lost", function()
      local entry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-001",
        isTracking = true,
        trackingTargetGUID = "CONTACT-001",
        speed = 300,
      })
      local uav = makeUnit({ guid = "UAV-001", course = {} })

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetContact").returns(nil)

      local reconState = makeReconState({ entry })
      local completed = Recon.processQueue({}, reconState)

      -- The specific tracking reason reaches the log; state keeps the coarse token greppable
      assert.is_true(hasErrorCall("state=tracking_failed"))
      assert.is_true(hasErrorCall("reason=tracking_target_lost"))
      assert.is_true(hasErrorCall("missionStatus=completed"))
      assert.is_true(entry.isFinished)
      assert.are.same({ entry }, completed)
    end)

    it("should complete normally when isTracking set but no trackingTargetGUID", function()
      local entry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-001",
        isTracking = true,
        trackingTargetGUID = nil,
        speed = 300,
      })
      local uav = makeUnit({ guid = "UAV-001", course = {} })

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(true)

      local reconState = makeReconState({ entry })
      local completed = Recon.processQueue({}, reconState)

      -- No trackingTargetGUID never enters the tracking path, so this is a normal completion
      assert.is_true(hasLogCall("recon", "action=complete_mission"))
      assert.is_true(entry.isFinished)
      assert.are.same({ entry }, completed)
    end)

    it("should finish mission via tracking failure when no speed configured", function()
      local entry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-001",
        isTracking = true,
        trackingTargetGUID = "CONTACT-001",
      })
      -- speed=nil cannot travel through the overrides table, so clear it explicitly
      entry.speed = nil
      local uav = makeUnit({ guid = "UAV-001", course = {} })

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(true)

      local reconState = makeReconState({ entry })
      local completed = Recon.processQueue({}, reconState)

      assert.is_true(hasErrorCall("reason=speed_not_configured"))
      assert.is_true(hasErrorCall("state=tracking_failed"))
      assert.is_true(entry.isFinished)
      assert.are.same({ entry }, completed)
    end)

    it("should not schedule operations twice when a settled entry is re-tracked", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001", isTracking = true })
      local uav = makeUnit({ guid = "UAV-001", course = {} })

      stub(GameApi, "ScenEdit_GetUnit").returns(uav)
      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "Tool_Range").returns(50)
      stub(GameApi, "VP_GetSide").returns({
        unitsBy = function() return { { name = "", guid = "UAV-001" } } end,
      })

      local reconState = makeReconState({ entry })

      -- Tick 1: course and endTime complete, so the entry settles and is handed to scheduling
      assert.are.same({ entry }, Recon.processQueue({}, reconState))
      assert.is_true(entry.isFinished)
      assert.is_true(entry.hasScheduledOperations)

      -- targetingProcess hands the still-airborne UAV a contact to shadow
      Recon.trackTargets(reconState, { { platformDBID = entry.unitDBID, target = { guid = "CONTACT-001" } } })
      assert.are.equal("CONTACT-001", entry.trackingTargetGUID)
      assert.is_false(entry.isFinished)

      -- Tick 2: the contact is lost, re-settling the entry
      stub(GameApi, "ScenEdit_GetContact").returns(nil)
      local completed = Recon.processQueue({}, reconState)

      assert.is_true(entry.isFinished)
      assert.are.same({}, completed)
    end)

    -- ========================================================================
    -- Satellite entry processing
    -- ========================================================================

    it("should finish satellite mission when endTime reached", function()
      local entry = makeSatelliteEntry()

      stub(GameUtils, "isAfterStartTime").returns(true)

      local reconState = makeReconState({ entry })
      local completed = Recon.processQueue({}, reconState)

      assert.is_true(entry.isFinished)
      assert.are.same({ entry }, completed)
    end)

    it("should not finish satellite mission before endTime", function()
      local entry = makeSatelliteEntry()

      stub(GameUtils, "isAfterStartTime").returns(false)

      local reconState = makeReconState({ entry })
      Recon.processQueue({}, reconState)

      assert.is_false(entry.isFinished)
    end)

    it("should finish SIGINT mission when endTime reached", function()
      local entry = makeSIGINTEntry()

      stub(GameUtils, "isAfterStartTime").returns(true)

      local reconState = makeReconState({ entry })
      local completed = Recon.processQueue({}, reconState)

      assert.is_true(entry.isFinished)
      assert.are.same({ entry }, completed)
    end)

    -- ========================================================================
    -- Mixed queue processing
    -- ========================================================================

    it("should process UAV and satellite entries independently", function()
      local uavEntry = makeUAVEntry()
      -- A distinct endTime keeps the stub below dispatching on the satellite alone;
      -- the builder default collides with makeUAVEntry's endTime
      local satEntry = makeSatelliteEntry({ endTime = "2026-02-14 09:00:00" })

      stub(GameUtils, "isAfterStartTime").invokes(function(time)
        -- UAV takeoff time not reached, satellite endTime reached
        if time == uavEntry.takeoffTime then return false end
        if time == satEntry.endTime then return true end
        return false
      end)

      local reconState = makeReconState({ uavEntry, satEntry })
      local completed = Recon.processQueue({}, reconState)

      assert.is_true(hasLogCall("recon", "reason=takeoff_time_not_reached"))
      -- The loop reached the satellite and settled it alone
      assert.is_true(satEntry.isFinished)
      assert.are.same({ satEntry }, completed)
    end)

    -- ========================================================================
    -- Batched logging
    -- ========================================================================

    it("should not emit any recon log when all entries are already finished", function()
      local entry1 = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001", isFinished = true })
      local entry2 = makeSatelliteEntry({ isFinished = true })

      local reconState = makeReconState({ entry1, entry2 })
      Recon.processQueue({}, reconState)

      assert.is_false(hasLogCall("recon", "."))
      assert.stub(errorStub).was_not.called()
    end)
  end)

  -- ============================================================================
  -- trackTargets
  -- ============================================================================

  describe("trackTargets", function()
    local UAVDBID = constants.PLATFORMS.BZK005
    local target = { guid = "CONTACT-001", latitude = 23.0, longitude = 119.0 }
    ---@type table[]|nil
    local aircraft
    local vpGetSideStub

    before_each(function()
      aircraft = {}
      vpGetSideStub = stub(GameApi, "VP_GetSide").invokes(function()
        return { unitsBy = function() return aircraft end }
      end)
    end)

    ---Build a tracking request for a target
    ---@param requestTarget table
    ---@param platformDBID? number
    ---@return SBJ__TrackingRequestEntry
    local function makeRequest(requestTarget, platformDBID)
      return { platformDBID = platformDBID or UAVDBID, target = requestTarget }
    end

    -- ========================================================================
    -- Request handling
    -- ========================================================================

    it("should assign an airborne UAV of the requested platform to an untracked target", function()
      local queueEntry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      aircraft = { { guid = "UAV-001" } }
      stub(GameApi, "ScenEdit_GetUnit").returns(
        makeUnit({ guid = "UAV-001", dbid = UAVDBID, condition = "Airborne" }))
      stub(GameApi, "Tool_Range").returns(50)

      Recon.trackTargets(makeReconState({ queueEntry }), { makeRequest(target) })

      assert.is_true(queueEntry.isTracking)
      assert.are.equal("CONTACT-001", queueEntry.trackingTargetGUID)
      assert.is_true(hasLogCall("recon", "action=assign_tracking"))
      assert.is_true(hasLogCall("recon", "guid=UAV%-001"))
      assert.is_true(hasLogCall("recon", "target=CONTACT%-001"))
    end)

    it("should sweep the side once for several requests", function()
      local entry1 = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      local entry2 = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-002" })
      aircraft = { { guid = "UAV-001" }, { guid = "UAV-002" } }
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        return makeUnit({ guid = guid, dbid = UAVDBID, condition = "Airborne" })
      end)
      stub(GameApi, "Tool_Range").returns(50)

      Recon.trackTargets(makeReconState({ entry1, entry2 }), {
        makeRequest({ guid = "CONTACT-001" }),
        makeRequest({ guid = "CONTACT-002" }),
      })

      assert.stub(vpGetSideStub).was.called(1)
      -- The first request commits UAV-001, so the second must fall through to UAV-002
      assert.are.equal("CONTACT-001", entry1.trackingTargetGUID)
      assert.are.equal("CONTACT-002", entry2.trackingTargetGUID)
    end)

    it("should skip the side sweep when the target is already tracked", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001", trackingTargetGUID = "CONTACT-001" })
      stub(GameApi, "ScenEdit_GetUnit").returns(makeUnit({ guid = "UAV-001" }))

      Recon.trackTargets(makeReconState({ entry }), { makeRequest(target) })

      assert.stub(vpGetSideStub).was_not.called()
    end)

    it("should sweep the side when the UAV tracking the target is destroyed", function()
      local entry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-001",
        trackingTargetGUID = "CONTACT-001",
      })
      stub(GameApi, "ScenEdit_GetUnit").returns(nil)

      Recon.trackTargets(makeReconState({ entry }), { makeRequest(target) })

      assert.stub(vpGetSideStub).was.called(1)
    end)

    it("should not track when VP_GetSide returns nil", function()
      local queueEntry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      vpGetSideStub.invokes(function() return nil end)

      Recon.trackTargets(makeReconState({ queueEntry }), { makeRequest(target) })

      assert.is_nil(queueEntry.trackingTargetGUID)
    end)

    it("should not track when the side has no aircraft", function()
      aircraft = nil

      Recon.trackTargets(makeReconState({}),
        { makeRequest({ guid = "CONTACT-001" }), makeRequest({ guid = "CONTACT-002" }) })

      -- A nil aircraft list would reach the UAV search and fail on ipairs
      assert.stub(vpGetSideStub).was.called(1)
    end)

    it("should do nothing for an empty request list", function()
      Recon.trackTargets(makeReconState({}), {})

      assert.stub(vpGetSideStub).was_not.called()
    end)

    it("should reassign a free UAV when the tracking entry is already finished", function()
      -- Same target GUID and a live unit, but the entry settled: processQueue skips it,
      -- so treating it as "already tracked" would strand the target permanently
      local settledEntry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-OLD",
        trackingTargetGUID = "CONTACT-001",
        isTracking = true,
        isFinished = true,
      })
      local freeEntry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-FREE" })
      local oldUAV = makeUnit({ guid = "UAV-OLD", dbid = UAVDBID, condition = "Airborne" })
      local freeUAV = makeUnit({ guid = "UAV-FREE", dbid = UAVDBID, condition = "Airborne" })
      aircraft = { { name = "", guid = "UAV-FREE" } }

      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "UAV-OLD" then return oldUAV end
        if guid == "UAV-FREE" then return freeUAV end
        return nil
      end)
      stub(GameApi, "Tool_Range").returns(50)

      Recon.trackTargets(makeReconState({ settledEntry, freeEntry }), { makeRequest(target) })

      assert.are.equal("CONTACT-001", freeEntry.trackingTargetGUID)
      assert.is_false(freeEntry.isFinished)
    end)

    it("should ignore satellite entries when looking for tracked UAV", function()
      -- unitGUID is what makes the entry look "already tracking"; only the type
      -- check keeps it out, so without it this request would skip the sweep
      local satEntry = makeSatelliteEntry({
        trackingTargetGUID = "CONTACT-001",
        unitGUID = "SAT-001",
      })
      stub(GameApi, "ScenEdit_GetUnit").returns(makeUnit({ guid = "SAT-001" }))

      Recon.trackTargets(makeReconState({ satEntry }), { makeRequest(target) })

      assert.stub(vpGetSideStub).was.called(1)
    end)

    -- ========================================================================
    -- UAV selection
    -- ========================================================================

    it("should assign closest available UAV from units list", function()
      local farUAV = makeUnit({
        guid = "UAV-FAR",
        dbid = UAVDBID,
        condition = "Airborne",
        latitude = 28.0,
        longitude = 122.0,
      })
      local closeUAV = makeUnit({
        guid = "UAV-CLOSE",
        dbid = UAVDBID,
        condition = "Airborne",
        latitude = 23.5,
        longitude = 119.5,
      })
      local farEntry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-FAR" })
      local queueEntry = makeUAVEntry({
        hasLaunched = true, unitGUID = "UAV-CLOSE", isFinished = true,
      })
      aircraft = { { guid = "UAV-FAR" }, { guid = "UAV-CLOSE" } }

      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "UAV-FAR" then return farUAV end
        if guid == "UAV-CLOSE" then return closeUAV end
        return nil
      end)
      stub(GameApi, "Tool_Range").invokes(function(pos)
        if pos.latitude == 28.0 then return 500 end -- farUAV
        return 100                                  -- closeUAV
      end)

      Recon.trackTargets(makeReconState({ farEntry, queueEntry }), { makeRequest(target) })

      assert.is_true(queueEntry.isTracking)
      assert.are.equal("CONTACT-001", queueEntry.trackingTargetGUID)
      assert.is_false(queueEntry.isFinished) -- Reactivated
      assert.is_nil(farEntry.trackingTargetGUID)
    end)

    it("should not assign a UAV that is not airborne", function()
      local queueEntry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      aircraft = { { guid = "UAV-001" } }
      stub(GameApi, "ScenEdit_GetUnit").returns(
        makeUnit({ guid = "UAV-001", dbid = UAVDBID, condition = "Landed" }))
      stub(GameApi, "Tool_Range").returns(50)

      Recon.trackTargets(makeReconState({ queueEntry }), { makeRequest(target) })

      assert.is_nil(queueEntry.trackingTargetGUID)
      assert.is_true(hasLogCall("recon", "reason=no_available_uav"))
    end)

    it("should not assign a UAV of a different platform", function()
      local queueEntry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      aircraft = { { guid = "UAV-001" } }
      stub(GameApi, "ScenEdit_GetUnit").returns(
        makeUnit({ guid = "UAV-001", dbid = 9999, condition = "Airborne" }))
      stub(GameApi, "Tool_Range").returns(50)

      Recon.trackTargets(makeReconState({ queueEntry }), { makeRequest(target) })

      assert.is_nil(queueEntry.trackingTargetGUID)
    end)

    it("should report an error when the closest UAV is not in the recon queue", function()
      aircraft = { { guid = "UAV-NOTINQUEUE" } }
      stub(GameApi, "ScenEdit_GetUnit").returns(
        makeUnit({ guid = "UAV-NOTINQUEUE", dbid = UAVDBID, condition = "Airborne" }))
      stub(GameApi, "Tool_Range").returns(50)

      Recon.trackTargets(makeReconState({}), { makeRequest(target) })

      assert.is_true(hasErrorCall("reason=uav_not_in_recon_queue"))
    end)

    it("should not select UAV beyond max distance threshold", function()
      local queueEntry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      aircraft = { { guid = "UAV-001" } }
      stub(GameApi, "ScenEdit_GetUnit").returns(
        makeUnit({ guid = "UAV-001", dbid = UAVDBID, condition = "Airborne" }))
      stub(GameApi, "Tool_Range").returns(1500)

      Recon.trackTargets(makeReconState({ queueEntry }), { makeRequest(target) })

      assert.is_nil(queueEntry.trackingTargetGUID)
    end)

    it("should skip UAV when Tool_Range returns nil", function()
      local queueEntry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      aircraft = { { guid = "UAV-001" } }
      stub(GameApi, "ScenEdit_GetUnit").returns(
        makeUnit({ guid = "UAV-001", dbid = UAVDBID, condition = "Airborne" }))
      stub(GameApi, "Tool_Range").returns(nil)

      Recon.trackTargets(makeReconState({ queueEntry }), { makeRequest(target) })

      assert.is_nil(queueEntry.trackingTargetGUID)
    end)

    it("should skip units that return nil from GetUnit", function()
      local queueEntry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      aircraft = { { guid = "UAV-001" } }
      stub(GameApi, "ScenEdit_GetUnit").returns(nil)

      Recon.trackTargets(makeReconState({ queueEntry }), { makeRequest(target) })

      assert.is_nil(queueEntry.trackingTargetGUID)
      assert.is_true(hasLogCall("recon", "reason=no_available_uav"))
    end)

    it("should not steal a UAV that is already tracking another target", function()
      local busyUAV = makeUnit({
        guid = "UAV-BUSY", dbid = UAVDBID, condition = "Airborne", latitude = 23.1, longitude = 119.1,
      })
      local freeUAV = makeUnit({
        guid = "UAV-FREE", dbid = UAVDBID, condition = "Airborne", latitude = 28.0, longitude = 122.0,
      })
      -- Also proves a tracker of a different target does not count as tracking this one
      local busyEntry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-BUSY",
        isTracking = true,
        trackingTargetGUID = "CONTACT-OTHER",
      })
      local freeEntry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-FREE" })
      aircraft = { { guid = "UAV-BUSY" }, { guid = "UAV-FREE" } }

      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "UAV-BUSY" then return busyUAV end
        if guid == "UAV-FREE" then return freeUAV end
        return nil
      end)
      -- The busy one is nearer, so distance alone would pick it
      stub(GameApi, "Tool_Range").invokes(function(pos)
        if pos.latitude == 23.1 then return 10 end
        return 100
      end)

      Recon.trackTargets(makeReconState({ busyEntry, freeEntry }), { makeRequest(target) })

      -- The nearer UAV keeps the target it was already watching
      assert.are.equal("CONTACT-OTHER", busyEntry.trackingTargetGUID)
      assert.are.equal("CONTACT-001", freeEntry.trackingTargetGUID)
    end)

    it("should leave the target unassigned when the only airborne UAV is already tracking", function()
      local busyEntry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-BUSY",
        isTracking = true,
        trackingTargetGUID = "CONTACT-OTHER",
      })
      aircraft = { { name = "", guid = "UAV-BUSY" } }

      stub(GameApi, "ScenEdit_GetUnit").returns(
        makeUnit({ guid = "UAV-BUSY", dbid = UAVDBID, condition = "Airborne" }))
      stub(GameApi, "Tool_Range").returns(10)

      Recon.trackTargets(makeReconState({ busyEntry }), { makeRequest(target) })

      assert.are.equal("CONTACT-OTHER", busyEntry.trackingTargetGUID)
      assert.is_true(hasLogCall("recon", "reason=no_available_uav"))
    end)

    it("should reuse a UAV whose tracking entry has finished", function()
      local settledEntry = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-SETTLED",
        isTracking = true,
        trackingTargetGUID = "CONTACT-OTHER",
        isFinished = true,
      })
      aircraft = { { name = "", guid = "UAV-SETTLED" } }

      stub(GameApi, "ScenEdit_GetUnit").returns(
        makeUnit({ guid = "UAV-SETTLED", dbid = UAVDBID, condition = "Airborne" }))
      stub(GameApi, "Tool_Range").returns(10)

      Recon.trackTargets(makeReconState({ settledEntry }), { makeRequest(target) })

      assert.are.equal("CONTACT-001", settledEntry.trackingTargetGUID)
      assert.is_false(settledEntry.isFinished)
    end)

    it("should not reassign a reused airframe whose newer active entry is already tracking", function()
      local olderFinished = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-REUSED",
        isFinished = true,
      })
      local activeTracking = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-REUSED",
        isTracking = true,
        trackingTargetGUID = "CONTACT-OTHER",
        isFinished = false,
      })
      aircraft = { { name = "", guid = "UAV-REUSED" } }

      stub(GameApi, "ScenEdit_GetUnit").returns(
        makeUnit({ guid = "UAV-REUSED", dbid = UAVDBID, condition = "Airborne" }))
      stub(GameApi, "Tool_Range").returns(10)

      Recon.trackTargets(makeReconState({ olderFinished, activeTracking }), { makeRequest(target) })

      assert.is_true(olderFinished.isFinished)
      assert.is_nil(olderFinished.trackingTargetGUID)
      assert.are.equal("CONTACT-OTHER", activeTracking.trackingTargetGUID)
      assert.is_true(hasLogCall("recon", "reason=no_available_uav"))
    end)

    it("should attach tracking to the latest entry when an airframe has prior finished sorties", function()
      local olderFinished = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-REUSED",
        isFinished = true,
      })
      local latestFinished = makeUAVEntry({
        hasLaunched = true,
        unitGUID = "UAV-REUSED",
        isFinished = true,
      })
      aircraft = { { name = "", guid = "UAV-REUSED" } }

      stub(GameApi, "ScenEdit_GetUnit").returns(
        makeUnit({ guid = "UAV-REUSED", dbid = UAVDBID, condition = "Airborne" }))
      stub(GameApi, "Tool_Range").returns(10)

      Recon.trackTargets(makeReconState({ olderFinished, latestFinished }), { makeRequest(target) })

      assert.is_true(olderFinished.isFinished)
      assert.is_nil(olderFinished.trackingTargetGUID)
      assert.is_false(latestFinished.isFinished)
      assert.are.equal("CONTACT-001", latestFinished.trackingTargetGUID)
    end)
  end)

  -- ============================================================================
  -- skipTransit
  -- ============================================================================

  describe("skipTransit", function()
    local course = {
      { latitude = 31.0, longitude = 116.0 },
      { latitude = 29.0, longitude = 119.0 },
      { latitude = 25.0, longitude = 121.0 },
    }
    local reconConfig = { debug = { enabled = true, skipTransit = true } }

    it("should jump the UAV to its second waypoint and keep the rest of its course", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001", course = course })
      local setUnitStub = stub(GameApi, "ScenEdit_SetUnit")

      Recon.skipTransit(reconConfig, makeReconState({ entry }), makeUnit({ guid = "UAV-001" }))

      assert.stub(setUnitStub).was.called_with({
        guid = "UAV-001",
        latitude = 29.0,
        longitude = 119.0,
        course = { course[2], course[3] },
      })
      assert.are.equal(3, #entry.course)
    end)

    it("should not move the UAV when debug is off", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001", course = course })
      local setUnitStub = stub(GameApi, "ScenEdit_SetUnit")

      Recon.skipTransit({ debug = { enabled = false, skipTransit = true } }, makeReconState({ entry }),
        makeUnit({ guid = "UAV-001" }))

      assert.stub(setUnitStub).was_not.called()
    end)

    it("should use the active entry, not a settled one holding the same airframe", function()
      local settled = makeUAVEntry({ unitGUID = "UAV-001", isFinished = true, course = { course[3], course[1] } })
      local active = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001", course = course })
      local setUnitStub = stub(GameApi, "ScenEdit_SetUnit")

      Recon.skipTransit(reconConfig, makeReconState({ settled, active }), makeUnit({ guid = "UAV-001" }))

      assert.stub(setUnitStub).was.called(1)
      assert.are.equal(29.0, setUnitStub.calls[1].vals[1].latitude)
    end)

    it("should not move an aircraft that flies no recon entry", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001", course = course })
      local setUnitStub = stub(GameApi, "ScenEdit_SetUnit")

      Recon.skipTransit(reconConfig, makeReconState({ entry }), makeUnit({ guid = "FIGHTER-001" }))

      assert.stub(setUnitStub).was_not.called()
    end)

    it("should not move a UAV whose course has a single waypoint", function()
      local entry = makeUAVEntry({ hasLaunched = true, unitGUID = "UAV-001" })
      local setUnitStub = stub(GameApi, "ScenEdit_SetUnit")

      Recon.skipTransit(reconConfig, makeReconState({ entry }), makeUnit({ guid = "UAV-001" }))

      assert.stub(setUnitStub).was_not.called()
    end)
  end)

  -- ============================================================================
  -- initQueue
  -- ============================================================================

  describe("initQueue", function()
    -- Positive: a UAV authored straight into config.red.recon.queue carries its own timings and
    -- must reach processQueue as a fully initialized entry, without going through addEntry
    it("should initialize a UAV authored directly in the config queue", function()
      local reconConfig = {
        queue = {
          {
            type = "UAV",
            templateId = "H6N_RECON_ISLAND",
            baseGUID = "BASE-001",
            unitDBID = constants.PLATFORMS.BZK005,
            course = {},
            speed = 450,
            takeoffTime = "2026-02-14 06:00:00",
            endTime = "2026-02-14 08:00:00",
          },
        },
      }
      local reconState = {}

      Recon.initQueue(reconConfig, reconState)

      local planned = reconState.queue[1]
      assert.is_false(planned.hasLaunched)
      assert.is_false(planned.isFinished)
      assert.is_false(planned.hasScheduledOperations)
      -- The plan's own timings survive init untouched
      assert.are.equal("2026-02-14 06:00:00", planned.takeoffTime)
      assert.are.equal("2026-02-14 08:00:00", planned.endTime)

      -- And it launches like any other entry on the next tick
      local uav = makeUnit({ guid = "UAV-001" })
      local base = makeBase({ embarkedUnits = { Aircraft = { "UAV-001" } } })
      stub(GameUtils, "isAfterStartTime").returns(true)
      stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
        if guid == "BASE-001" then return base end
        if guid == "UAV-001" then return uav end
        return nil
      end)
      stub(GameApi, "ScenEdit_SetDoctrine")

      Recon.processQueue({}, reconState)

      assert.is_true(planned.hasLaunched)
      assert.are.equal("UAV-001", planned.unitGUID)
    end)

    it("should reset UAV, satellite and SIGINT entries in a mixed queue", function()
      local reconConfig = {
        queue = {
          {
            type = "UAV",
            baseGUID = "BASE-001",
            unitDBID = constants.PLATFORMS.BZK005,
            course = {},
            speed = 200,
          },
          { type = "satellite", endTime = "2026-02-14 10:00:00" },
          { type = "SIGINT",    endTime = "2026-02-14 11:00:00" },
          {
            type = "UAV",
            baseGUID = "BASE-002",
            unitDBID = constants.PLATFORMS.BZK005,
            course = {},
            speed = 250,
          },
        },
      }
      local reconState = {}

      Recon.initQueue(reconConfig, reconState)

      assert.are.equal(4, #reconState.queue)
      assert.is_false(reconState.queue[1].hasLaunched)
      assert.is_false(reconState.queue[1].isFinished)
      assert.is_false(reconState.queue[2].isFinished)
      assert.is_false(reconState.queue[3].isFinished)
      assert.is_false(reconState.queue[4].hasLaunched)
      assert.is_false(reconState.queue[4].isFinished)
      -- Every entry type gates follow-on scheduling on this flag, so all four are reset
      for index = 1, 4 do
        assert.is_false(reconState.queue[index].hasScheduledOperations)
      end
    end)

    it("should handle empty queue config", function()
      local reconConfig = { queue = {} }
      local reconState = {}

      Recon.initQueue(reconConfig, reconState)

      assert.is_table(reconState.queue)
      assert.are.equal(0, #reconState.queue)
    end)

    it("should deep copy the config queue to avoid mutating the original", function()
      local reconConfig = { queue = { { type = "satellite", endTime = "2026-02-14 08:00:00" } } }
      local reconState = {}
      local deepCopySpy = spy.on(Utils, "deepCopy")
      Recon.initQueue(reconConfig, reconState)

      assert.spy(deepCopySpy).was.called()
      -- Original should not have isFinished field
      assert.is_nil(reconConfig.queue[1].isFinished)
    end)
  end)

  -- ============================================================================
  -- addEntry (UAV insertion into satellite reconnaissance gaps)
  -- ============================================================================

  describe("addEntry", function()
    -- Fixed timeline (all timestamps are abstract numbers mapped from datetime strings,
    -- keeping tests timezone-independent):
    --   most recent pass end = 4000, current = 5000, next pass end = 8000
    local CURRENT_TIMESTAMP = 5000
    local TIMESTAMPS = {
      ["2026-02-14 03:00:00"] = 3000, -- old UAV takeoff (outside window)
      ["2026-02-14 03:30:00"] = 3500, -- old UAV end (outside window)
      ["2026-02-14 04:00:00"] = 4000, -- most recent satellite pass end
      ["2026-02-14 05:30:00"] = 5500, -- in-window UAV takeoff
      ["2026-02-14 07:00:00"] = 7000, -- in-window UAV end
      ["2026-02-14 08:00:00"] = 8000, -- next satellite pass end
    }

    ---Create a UAV queue entry template (no runtime fields)
    ---@param overrides? table
    ---@return table
    local function makeUAVTemplate(overrides)
      local template = {
        templateId = "TEST_RECON_1",
        type = "UAV",
        baseGUID = "BASE-001",
        unitDBID = constants.PLATFORMS.BZK005,
        course = { { latitude = 24.5, longitude = 120.5 } },
        speed = 200,
        isTracking = false
      }
      if overrides then
        for k, v in pairs(overrides) do template[k] = v end
      end
      return template
    end

    ---Stub time helpers so addEntry sees the fixed timeline above
    ---@param flightTime number Flight time (seconds) returned for the template course
    local function stubTimeline(flightTime)
      stub(GameApi, "ScenEdit_CurrentTime").returns(CURRENT_TIMESTAMP)
      stub(GameUtils, "calculatePathDistanceAndTime").returns(100, flightTime)
      stub(Utils, "parseDatetimeToTimestamp").invokes(function(datetimeStr)
        local timestamp = TIMESTAMPS[datetimeStr]
        if not timestamp then
          error("No test timestamp mapping for: " .. tostring(datetimeStr))
        end
        return timestamp
      end)
    end

    it("should insert UAV entry when flight ends by the next pass", function()
      stubTimeline(2500) -- UAV end = 7500 <= next pass end 8000
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
      }
      local reconState = makeReconState(queue)
      local template = makeUAVTemplate()

      local result = Recon.addEntry(reconState, template)

      assert.is_not_nil(result)
      assert.are.equal(3, #reconState.queue)
      local inserted = reconState.queue[3]
      assert.are.equal("UAV", inserted.type)
      assert.is_false(inserted.hasLaunched)
      assert.is_false(inserted.isFinished)
      assert.is_false(inserted.hasScheduledOperations)
      assert.is_nil(inserted.trackingTargetGUID)
      assert.are.equal(os.date(constants.UTC_DATE_FORMAT, CURRENT_TIMESTAMP), inserted.takeoffTime)
      assert.are.equal(os.date(constants.UTC_DATE_FORMAT, CURRENT_TIMESTAMP + 2500), inserted.endTime)
    end)

    it("should not mutate the entry template on insertion", function()
      stubTimeline(2500)
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
      }
      local reconState = makeReconState(queue)
      local template = makeUAVTemplate()

      local result = Recon.addEntry(reconState, template)

      assert.is_not_nil(result)
      assert.are_not.equal(template, reconState.queue[3])
      assert.is_nil(template.hasLaunched)
      assert.is_nil(template.takeoffTime)
      assert.is_nil(template.endTime)
    end)

    it("should anchor takeoff and end times to the provided startTime", function()
      -- current=5000 is ignored; startTime=5500, flight 2000 => end 7500 <= next pass 8000
      stubTimeline(2000)
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, makeUAVTemplate(), "2026-02-14 05:30:00")

      assert.is_not_nil(result)
      assert.are.equal(os.date(constants.UTC_DATE_FORMAT, 5500), result and result.takeoffTime)
      assert.are.equal(os.date(constants.UTC_DATE_FORMAT, 7500), result and result.endTime)
    end)

    it("should return nil when startTime pushes the flight end past the next pass", function()
      -- from current=5000 the same flight (3000) lands exactly at 8000 and fits;
      -- anchored at startTime=5500 it ends at 8500 > 8000 and must be rejected.
      stubTimeline(3000)
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, makeUAVTemplate(), "2026-02-14 05:30:00")

      assert.is_nil(result)
      assert.are.equal(2, #reconState.queue)
    end)

    it("should return nil when no upcoming entry exists", function()
      stubTimeline(3500)
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, makeUAVTemplate())

      assert.is_nil(result)
      assert.are.equal(1, #reconState.queue)
    end)

    it("should return nil when flight ends after next pass endTime", function()
      stubTimeline(3500) -- UAV end = 8500 > next pass end 8000
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, makeUAVTemplate())

      assert.is_nil(result)
      assert.are.equal(2, #reconState.queue)
    end)

    it("should return nil when an unfinished UAV already covers the window", function()
      -- 2500 keeps the flight itself admissible (end 7500 <= next pass 8000), so the only
      -- thing that can block insertion is the templateId dedup under test
      stubTimeline(2500)
      local template = makeUAVTemplate()
      local blockingUAV = makeUAVEntry({
        templateId = template.templateId, -- matching is by templateId, not course content
        takeoffTime = "2026-02-14 05:30:00",
        endTime = "2026-02-14 08:00:00",
      })
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
        blockingUAV,
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, template)

      assert.is_nil(result)
      assert.are.equal(3, #reconState.queue)
    end)

    it("should insert when the same-template UAV in window is already finished", function()
      stubTimeline(2500)
      local template = makeUAVTemplate()
      local finishedUAV = makeUAVEntry({
        templateId = template.templateId,
        takeoffTime = "2026-02-14 05:30:00",
        endTime = "2026-02-14 08:00:00",
        isFinished = true,
      })
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
        finishedUAV,
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, template)

      assert.is_not_nil(result)
      assert.are.equal(4, #reconState.queue)
    end)

    it("should insert when the same-template UAV flew before the window", function()
      stubTimeline(2500)
      local template = makeUAVTemplate()
      local oldUAV = makeUAVEntry({
        templateId = template.templateId,
        takeoffTime = "2026-02-14 03:00:00",
        endTime = "2026-02-14 03:30:00",
      })
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
        oldUAV,
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, template)

      assert.is_not_nil(result)
      assert.are.equal(4, #reconState.queue)
    end)

    it("should insert when the in-window UAV belongs to a different template", function()
      stubTimeline(2500)
      local template = makeUAVTemplate()
      local otherTemplateUAV = makeUAVEntry({
        templateId = "OTHER_RECON_1",
        course = template.course, -- identical course must not cause a match
        takeoffTime = "2026-02-14 05:30:00",
        endTime = "2026-02-14 08:00:00",
      })
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
        otherTemplateUAV,
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, template)

      assert.is_not_nil(result)
      assert.are.equal(4, #reconState.queue)
    end)

    it("should insert when the in-window UAV has no templateId", function()
      stubTimeline(2500)
      local legacyUAV = makeUAVEntry({
        takeoffTime = "2026-02-14 05:30:00",
        endTime = "2026-02-14 08:00:00",
      })
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
        legacyUAV,
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, makeUAVTemplate())

      assert.is_not_nil(result)
      assert.are.equal(4, #reconState.queue)
    end)

    it("should insert when flight end exactly equals next pass endTime", function()
      stubTimeline(3000) -- UAV end = 8000 == next pass end 8000
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, makeUAVTemplate())

      assert.is_not_nil(result)
      assert.are.equal(3, #reconState.queue)
    end)

    it("should return nil when UAV covers window with no past pass", function()
      -- Admissible flight time, so the dedup is what must reject this, not the window bound
      stubTimeline(2500)
      local template = makeUAVTemplate()
      local coveringUAV = makeUAVEntry({
        templateId = template.templateId,
        takeoffTime = "2026-02-14 03:00:00",
        endTime = "2026-02-14 07:00:00",
      })
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
        coveringUAV,
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, template)

      assert.is_nil(result)
      assert.are.equal(2, #reconState.queue)
    end)

    it("should return nil for an empty queue", function()
      stubTimeline(3500)
      local reconState = makeReconState({})

      local result = Recon.addEntry(reconState, makeUAVTemplate())

      assert.is_nil(result)
      assert.are.equal(0, #reconState.queue)
    end)

    it("should insert using the satellite boundary, ignoring a previously inserted UAV", function()
      local TS = {
        ["2026-02-14 04:00:00"] = 4000,  -- satellite pass already ended
        ["2026-02-14 05:00:00"] = 5000,  -- inserted UAV takeoff
        ["2026-02-14 08:00:00"] = 8000,  -- most recent satellite pass end
        ["2026-02-14 08:30:00"] = 8500,  -- inserted UAV end (before next satellite)
        ["2026-02-14 12:00:00"] = 12000, -- next satellite pass end
      }
      stub(GameApi, "ScenEdit_CurrentTime").returns(8100)
      stub(GameUtils, "calculatePathDistanceAndTime").returns(100, 500) -- end = 8600
      stub(Utils, "parseDatetimeToTimestamp").invokes(function(datetimeStr)
        local timestamp = TS[datetimeStr]
        if not timestamp then
          error("No test timestamp mapping for: " .. tostring(datetimeStr))
        end
        return timestamp
      end)

      local template = makeUAVTemplate()
      local insertedUAV = makeUAVEntry({
        templateId = template.templateId,
        takeoffTime = "2026-02-14 05:00:00",
        endTime = "2026-02-14 08:30:00",
      })
      local queue = {
        makeSatelliteEntry({ endTime = "2026-02-14 04:00:00", isFinished = true }),
        makeSatelliteEntry({ endTime = "2026-02-14 08:00:00" }),
        makeSatelliteEntry({ endTime = "2026-02-14 12:00:00" }),
        insertedUAV,
      }
      local reconState = makeReconState(queue)

      local result = Recon.addEntry(reconState, template)

      assert.is_not_nil(result)
      assert.are.equal(5, #reconState.queue)
    end)
  end)
end)
