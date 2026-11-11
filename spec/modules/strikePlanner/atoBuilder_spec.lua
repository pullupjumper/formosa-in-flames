---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- AtoBuilder Unit Tests
local AtoBuilder = require("src.modules.strikePlanner.atoBuilder")
local Utils = require("src.utils.utils")
local GameApi = require("src.utils.gameApi")
local Logger = require("src.utils.logger")
local TargetingProcess = require("src.modules.strikePlanner.targetingProcess")
local BaseConfig = require("src.core.config")
local StubTracker = require("spec.support.stubTracker")
local LogRows = require("spec.support.logRows")

-- Note: package timing math (flight time, lead times, durations, tanker coordination)
-- is covered by packageTiming_spec. These tests focus on AtoBuilder's own
-- responsibilities: target gating, aircraft validation, wave assembly, orchestration,
-- and logging. Timing is only asserted to be applied end-to-end, not recomputed here.
--
-- Observation window: stubClock pins the current time and the parsed batch time to the
-- same timestamp, which puts every operation inside its window. Tests that need
-- pre-trigger or expired states stub the two values apart.

describe("AtoBuilder", function()
  -- The two reports AtoBuilder emits, told apart by scope rather than tag
  local OPERATIONS_LOG_SCOPE = "dynamicAirOperations"
  local TIMING_LOG_SCOPE = "dynamicAirTiming"

  ---@type luassert.spy
  local logStub
  ---@type luassert.spy
  local errorStub
  ---@type luassert.spy
  local warnStub

  local trackStub = StubTracker.track

  before_each(function()
    logStub = trackStub(stub(Logger, "log"))
    errorStub = trackStub(stub(Logger, "error"))
    warnStub = trackStub(stub(Logger, "warn"))
  end)

  after_each(function()
    StubTracker.revertAll()
  end)

  -- ============================================================================
  -- Shared mock data builders
  -- ============================================================================

  ---Create a recon-triggered operation batch entry
  ---@param overrides? table
  ---@return table
  local function makeReconEntry(overrides)
    local entry = { time = "2026-02-14 00:00:00", delay = 0, type = "satellite" }
    if overrides then
      for k, v in pairs(overrides) do entry[k] = v end
    end
    return entry
  end

  ---Create a striker deployment descriptor
  ---@param overrides? table
  ---@return table
  local function makeStriker(overrides)
    local striker = { baseGUID = "BASE-1", unitCount = 1, unitDBID = 100, weaponDBID = 200 }
    if overrides then
      for k, v in pairs(overrides) do striker[k] = v end
    end
    return striker
  end

  ---Create a fixed HSINCHU/Radar target configuration
  ---@param overrides? table
  ---@return table
  local function makeTarget(overrides)
    local target = {
      objs = { { baseName = "HSINCHU", subTypes = { "Radar" } } },
      contactAge = 300,
      minTargetCount = 1
    }
    if overrides then
      for k, v in pairs(overrides) do target[k] = v end
    end
    return target
  end

  ---Create a strike package template
  ---@param overrides? table
  ---@return table
  local function makeStrikePackage(overrides)
    local packageTemplate = {
      timeToReady = 5,
      striker = makeStriker(),
      target = makeTarget()
    }
    if overrides then
      for k, v in pairs(overrides) do packageTemplate[k] = v end
    end
    return packageTemplate
  end

  ---Create an air operation carrying a wave template
  ---@param overrides? table Wave template fields
  ---@return table
  local function makeAirOperation(overrides)
    local waveTemplate = {
      name = "STRIKE/1",
      isFirstWave = true,
      strikeInterval = 0,
      packages = { makeStrikePackage() }
    }
    if overrides then
      for k, v in pairs(overrides) do waveTemplate[k] = v end
    end
    return { type = "air", executed = false, template = waveTemplate }
  end

  ---Create an air operation with no wave template, which can never be executed
  ---@return table
  local function makeTemplatelessAirOperation()
    return { type = "air", executed = false }
  end

  ---Create the strike planner state AtoBuilder reads
  ---@param operationBatches table[] Recon-triggered operation batches
  ---@param overrides? table Optional airTaskingOrder, targetlist or generatedOperations
  ---@return table
  local function makePlannerState(operationBatches, overrides)
    overrides = overrides or {}
    return {
      air = { airTaskingOrder = overrides.airTaskingOrder or {} },
      targetlist = overrides.targetlist or {},
      dynamicOperations = {
        enabled = true,
        reconTriggeredOperationBatches = operationBatches,
        generatedOperations = overrides.generatedOperations or { air = {}, ground = {} }
      }
    }
  end

  ---Create full typed config for AtoBuilder tests
  ---@return SBJ__Config
  local function makeConfig()
    return Utils.deepCopy(BaseConfig) --[[@as SBJ__Config]]
  end

  -- ============================================================================
  -- Shared stub helpers
  -- ============================================================================

  ---Stub current time and datetime parsing to the same fixed timestamp
  ---@param timestamp? integer Defaults to 1000
  local function stubClock(timestamp)
    timestamp = timestamp or 1000
    trackStub(stub(GameApi, "ScenEdit_CurrentTime").returns(timestamp))
    trackStub(stub(Utils, "parseDatetimeToTimestamp").returns(timestamp))
  end

  ---Attach a single recon-triggered operation to its batch
  ---The batch gets a real operations array so execution and abandonment can be asserted.
  ---@param reconEntry table Batch owning the operation; mutated in place
  ---@param operation table The single air operation the batch yields
  local function attachOperation(reconEntry, operation)
    reconEntry.operations = { operation }
  end

  ---Stub target evaluation to return a fixed target list
  ---@param targets? string[] Defaults to a single "TGT-1"
  local function stubTargets(targets)
    trackStub(stub(TargetingProcess, "processTargets").returns(targets or { "TGT-1" }))
  end

  ---Stub aircraft availability for every base and aircraft read in one pass
  ---@param bases? table<string, string[]> Embarked aircraft GUIDs keyed by base GUID
  ---@param aircraftResolver? fun(guid: string): table|nil Resolves a single aircraft; defaults to dbid 100, unassigned
  ---@return luassert.spy # The ScenEdit_GetUnit stub, for counting base reads
  local function stubBases(bases, aircraftResolver)
    return trackStub(stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
      if bases and bases[guid] then
        return { guid = guid, embarkedUnits = { Aircraft = bases[guid] } }
      end
      if aircraftResolver then
        return aircraftResolver(guid)
      end
      return { dbid = 100, mission = nil }
    end))
  end

  ---Count how many times a base unit was read through the given ScenEdit_GetUnit stub
  ---@param getUnitStub luassert.spy The stub returned by stubBases
  ---@param baseGUID string GUID of the base to count reads for
  ---@return integer # Number of reads of that base
  local function countBaseReads(getUnitStub, baseGUID)
    local reads = 0
    for _, call in ipairs(getUnitStub.calls) do
      if call.vals[1] == baseGUID then
        reads = reads + 1
      end
    end
    return reads
  end

  ---Find a Logger.log call for the given report scope containing the text
  ---Both reports share one tag, so the scope is what tells them apart.
  ---@param logScope string Report scope, OPERATIONS_LOG_SCOPE or TIMING_LOG_SCOPE
  ---@param text string Plain substring to search for in the message
  ---@return boolean # Whether a matching call was found
  local function hasLogCall(logScope, text)
    for _, call in ipairs(logStub.calls) do
      local message = call.vals[2]
      if message and string.find(message, logScope, 1, true) and string.find(message, text, 1, true) then
        return true
      end
    end
    return false
  end

  ---Find a Logger.error call containing the text
  ---@param text string Plain substring to search for in the message
  ---@return boolean # Whether a matching call was found
  local function hasErrorCall(text)
    for _, call in ipairs(errorStub.calls) do
      if call.vals[1] and string.find(call.vals[1], text, 1, true) then
        return true
      end
    end
    return false
  end

  -- ============================================================================
  -- Positive: Configuration and Basic Flow
  -- ============================================================================

  -- Positive: successful ATO wave insertion with fixed targets
  it("should create and insert ATO wave for fixed target package", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/AB/1",
      strikeInterval = 120,
      packages = { makeStrikePackage({ timeToReady = 10, striker = makeStriker({ unitCount = 2 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry }, {
      targetlist = {
        { name = "HSINCHU/Radar", subType = "Radar", guid = "TGT-1" }
      }
    })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2", "AC-3", "AC-4" } })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    -- Naming and registration happen together: the generated name is registered and executed
    assert.is_true(plannerState.dynamicOperations.generatedOperations.air["STRIKE/AB/1/DYN-SAT-01"])
    assert.is_true(operation.executed)
    assert.are.equal("STRIKE/AB/1/DYN-SAT-01", operation.planName)
    assert.is_true(reconEntry.executed)
    local wave = plannerState.air.airTaskingOrder["STRIKE/AB/1/DYN-SAT-01"]
    assert.is_table(wave)
    assert.is_true(wave.isActivated)
    assert.is_false(wave.hasLaunched)
    assert.are.equal(1, #wave.packages)
  end)

  -- Positive: wave structure has correct fields and timing is applied end-to-end
  it("should create wave with correct structural fields", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      strikeInterval = 180,
      packages = { makeStrikePackage({ timeToReady = 8 }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2" } })

    AtoBuilder.build(makeConfig(), plannerState, {})

    local wave = plannerState.air.airTaskingOrder["STRIKE/1/DYN-SAT-01"]

    -- Verify wave structure
    assert.are.equal("STRIKE/1/DYN-SAT-01", wave.name)
    assert.is_true(wave.isActivated)
    assert.is_true(wave.isFirstWave)
    assert.is_false(wave.hasLaunched)
    assert.are.equal(180, wave.strikeInterval)

    -- Verify package structure
    local packageData = wave.packages[1]
    assert.are.equal(8, packageData.timeToReady)
    assert.is_false(packageData.hasLaunched)
    assert.is_table(packageData.loadoutStatus)
    assert.is_false(packageData.loadoutStatus.isLoadoutInitiated)
    assert.is_nil(packageData.loadoutStatus.loadoutInitiatedTime)
    assert.is_nil(packageData.loadoutStatus.expectedReadyTime)
    assert.is_nil(packageData.loadoutStatus.loadoutStartTime)

    -- Timing is applied by PackageTiming (values verified in packageTiming_spec)
    assert.is_string(packageData.striker.startTime)
    assert.is_string(packageData.striker.endTime)
  end)

  -- ============================================================================
  -- Positive: Dynamic Target Filtering
  -- ============================================================================

  -- Positive: dynamic target filtering
  it("should create ATO wave with dynamic target filtering", function()
    local reconEntry = makeReconEntry({ type = "aircraft" })
    local operation = makeAirOperation({
      name = "ANTISHIP/1",
      isFirstWave = false,
      packages = { makeStrikePackage({
        striker = makeStriker({ unitCount = 2 }),
        target = {
          areas = { { "RP-1", "RP-2", "RP-3", "RP-4" } },
          filterNames = { "findNavalTargets" },
          contactAge = 600,
          minTargetCount = 1
        }
      }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(2000)
    attachOperation(reconEntry, operation)
    stubTargets({ "SHIP-1", "SHIP-2" })
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2", "AC-3" } })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    assert.is_table(plannerState.air.airTaskingOrder["ANTISHIP/1/DYN-AIRCRAFT-01"])
  end)

  -- ============================================================================
  -- Positive: Partial Validation and Multiple Operations
  -- ============================================================================

  -- Positive: partial validation passes valid packages only
  it("should insert wave with only validated packages when some fail", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      strikeInterval = 300,
      packages = {
        -- Package 1: has targets
        makeStrikePackage({
          striker = makeStriker({ unitCount = 2 }),
          target = makeTarget({ objs = { { baseName = "TAOYUAN", subTypes = { "Runway" } } } })
        }),
        -- Package 2: insufficient targets (needs 10)
        makeStrikePackage({
          striker = makeStriker({ baseGUID = "BASE-2", unitCount = 2 }),
          target = makeTarget({ minTargetCount = 10 })
        })
      }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    -- Package 1 (TAOYUAN) gets 3 targets, Package 2 (HSINCHU) gets 1 target (needs 10)
    trackStub(stub(TargetingProcess, "processTargets").invokes(function(_, _, params)
      local targetConfig = params.targetConfig
      if targetConfig and targetConfig.objs and targetConfig.objs[1]
          and targetConfig.objs[1].baseName == "TAOYUAN" then
        return { "TGT-1", "TGT-2", "TGT-3" }
      end
      return { "TGT-4" }
    end))
    stubBases({
      ["BASE-1"] = { "AC-1", "AC-2", "AC-3", "AC-4" },
      ["BASE-2"] = { "AC-1", "AC-2", "AC-3", "AC-4" }
    })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    local wave = plannerState.air.airTaskingOrder["STRIKE/1/DYN-SAT-01"]
    assert.is_table(wave)
    -- Only package 1 should be in the wave (package 2 failed target validation)
    assert.are.equal(1, #wave.packages)
  end)

  -- Positive: first executable package can come from a later template index
  it("should calculate timing when earlier package is skipped", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      strikeInterval = 300,
      packages = {
        makeStrikePackage({
          striker = makeStriker({ baseGUID = "BASE-1" }),
          target = makeTarget({ objs = { { baseName = "TAOYUAN", subTypes = { "Runway" } } }, minTargetCount = 10 })
        }),
        makeStrikePackage({
          striker = makeStriker({ baseGUID = "BASE-2" }),
          target = makeTarget({ minTargetCount = 1 })
        })
      }
    })

    local plannerState = makePlannerState({ reconEntry })

    trackStub(stub(GameApi, "ScenEdit_CurrentTime").returns(1000))
    trackStub(stub(Utils, "parseDatetimeToTimestamp").invokes(function(datetime)
      if type(datetime) ~= "string" then
        error("expected datetime string")
      end
      return 1000
    end))
    attachOperation(reconEntry, operation)
    trackStub(stub(TargetingProcess, "processTargets").invokes(function(_, _, params)
      local targetConfig = params.targetConfig
      if targetConfig and targetConfig.objs and targetConfig.objs[1]
          and targetConfig.objs[1].baseName == "TAOYUAN" then
        return { "TGT-1" }
      end
      return { "TGT-2" }
    end))
    stubBases({ ["BASE-2"] = { "AC-1", "AC-2" } })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    local wave = plannerState.air.airTaskingOrder["STRIKE/1/DYN-SAT-01"]
    assert.are.equal(1, #wave.packages)
    assert.are.equal("BASE-2", wave.packages[1].striker.baseGUID)
    assert.is_string(wave.packages[1].striker.startTime)
  end)

  -- ============================================================================
  -- Negative: Tanker Mission Validation
  -- ============================================================================

  ---Build one wave whose only package carries the given tanker descriptor
  ---BASE-1 holds plenty of strikers and tankers, so aircraft supply never decides the outcome.
  ---@param tanker table Tanker deployment descriptor
  ---@return boolean built Result of AtoBuilder.build
  ---@return table plannerState
  local function buildWithTanker(tanker)
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/TANKER/CASE",
      packages = { makeStrikePackage({ tanker = tanker }) }
    })
    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    stubBases({ ["BASE-1"] = { "S1", "S2", "T1", "T2", "T3", "T4" } }, function(guid)
      if string.sub(guid, 1, 1) == "S" then return { dbid = 100, mission = nil } end
      return { dbid = 102, mission = nil }
    end)
    trackStub(stub(GameApi, "ScenEdit_GetReferencePoint").returns(nil))
    trackStub(stub(GameApi, "Tool_Range").returns(200))
    trackStub(stub(GameApi, "ScenEdit_QueryDB").returns({ ranges = { land = { max = 50 } } }))

    return AtoBuilder.build(makeConfig(), plannerState, {}), plannerState
  end

  ---@param unitCount integer|nil
  ---@param missions table
  ---@return table
  local function makeTanker(unitCount, missions)
    return { baseGUID = "BASE-1", unitCount = unitCount, unitDBID = 102, weaponDBID = 0, missionCreationParams = missions }
  end

  local function assertTankerRejected(tanker, reason)
    local built, plannerState = buildWithTanker(tanker)

    assert.is_false(built)
    assert.is_nil(plannerState.air.airTaskingOrder["STRIKE/TANKER/CASE/DYN-SAT-01"])
    local rejection
    for _, call in ipairs(logStub.calls) do
      rejection = rejection or LogRows.find(call.vals[2], { role = "tanker", reason = reason })
    end
    assert.is_not_nil(rejection)
  end

  it("should reject a multi-mission tanker with no missions", function()
    assertTankerRejected(makeTanker(2, {}), "empty_tanker_missions")
  end)

  it("should reject tanker unit count that does not divide evenly across missions", function()
    assertTankerRejected(makeTanker(3, {
      { name = "AAR-1", type = "support", opts = {} },
      { name = "AAR-2", type = "support", opts = {} }
    }), "indivisible_tanker_unit_count")
  end)

  it("should reject a multi-mission tanker with zero units", function()
    assertTankerRejected(makeTanker(0, {
      { name = "AAR-1", type = "support", opts = {} },
      { name = "AAR-2", type = "support", opts = {} }
    }), "indivisible_tanker_unit_count")
  end)

  it("should reject a multi-mission tanker with no unit count", function()
    assertTankerRejected(makeTanker(nil, {
      { name = "AAR-1", type = "support", opts = {} }
    }), "indivisible_tanker_unit_count")
  end)

  it("should reject an empty tanker mission name", function()
    assertTankerRejected(makeTanker(2, {
      { name = "AAR-1", type = "support", opts = {} },
      { name = "", type = "support", opts = {} }
    }), "invalid_tanker_mission_name")
  end)

  it("should reject a non-string tanker mission name", function()
    assertTankerRejected(makeTanker(2, {
      { name = "AAR-1", type = "support", opts = {} },
      { name = 7, type = "support", opts = {} }
    }), "invalid_tanker_mission_name")
  end)

  it("should reject a missing tanker mission name", function()
    assertTankerRejected(makeTanker(2, {
      { type = "support", opts = {} },
      { name = "AAR-2", type = "support", opts = {} }
    }), "invalid_tanker_mission_name")
  end)

  it("should reject duplicate tanker mission names", function()
    assertTankerRejected(makeTanker(2, {
      { name = "AAR-DUPLICATE", type = "support", opts = {} },
      { name = "AAR-DUPLICATE", type = "support", opts = {} }
    }), "duplicate_tanker_mission_name")
  end)

  it("should accept a multi-mission tanker with an even split and distinct names", function()
    local built, plannerState = buildWithTanker(makeTanker(4, {
      { name = "AAR-1", type = "support", opts = {} },
      { name = "AAR-2", type = "support", opts = {} }
    }))

    assert.is_true(built)
    assert.is_table(plannerState.air.airTaskingOrder["STRIKE/TANKER/CASE/DYN-SAT-01"])
  end)

  it("should accept a single-mission tanker without multi-mission checks", function()
    local built = buildWithTanker(makeTanker(3, { name = "AAR-1", type = "support", opts = {} }))

    assert.is_true(built)
  end)

  -- ============================================================================
  -- Positive: Recon Trigger Timing
  -- ============================================================================

  -- Positive: recon entry delay handled
  it("should handle recon entry delay correctly", function()
    local reconEntry = makeReconEntry({ delay = 500 })
    local operation = makeAirOperation()

    local plannerState = makePlannerState({ reconEntry })

    trackStub(stub(GameApi, "ScenEdit_CurrentTime").returns(2000))
    -- parseDatetimeToTimestamp returns 1000, plus delay 500 = window opens at 1500
    trackStub(stub(Utils, "parseDatetimeToTimestamp").returns(1000))
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2" } })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    assert.is_true(operation.executed)
  end)

  -- ============================================================================
  -- Negative: Configuration Guards
  -- ============================================================================

  -- Negative: dynamicOperations disabled
  it("should return false when dynamicOperations is disabled", function()
    local plannerState = {
      dynamicOperations = { enabled = false }
    }
    assert.is_false(AtoBuilder.build(makeConfig(), plannerState, {}))
  end)

  -- Negative: reconTriggeredOperationBatches empty
  it("should return false when reconTriggeredOperationBatches is empty", function()
    local plannerState = {
      dynamicOperations = { enabled = true, reconTriggeredOperationBatches = {} }
    }
    trackStub(stub(GameApi, "ScenEdit_CurrentTime").returns(1000))

    assert.is_false(AtoBuilder.build(makeConfig(), plannerState, {}))
  end)

  -- Negative: no air operations pending
  it("should return false when no air operations are pending", function()
    local groundOperation = { type = "ground", executed = false, template = { name = "GND/1" } }
    local plannerState = {
      dynamicOperations = {
        enabled = true,
        reconTriggeredOperationBatches = {
          { time = "2026-02-14 00:00:00", delay = 0, operations = { groundOperation } }
        }
      }
    }
    stubClock(1000)

    assert.is_false(AtoBuilder.build(makeConfig(), plannerState, {}))
    -- The ground operation is not ours to touch
    assert.is_false(groundOperation.executed)
    assert.stub(logStub).was_not.called()
  end)

  -- ============================================================================
  -- Negative: Trigger and Template
  -- ============================================================================

  -- Negative: trigger time not reached
  it("should return false when trigger time has not been reached", function()
    local reconEntry = makeReconEntry({ time = "2026-02-14 12:00:00", delay = 600 })
    local operation = { type = "air", executed = false, template = { name = "STRIKE/1" } }
    local plannerState = {
      dynamicOperations = {
        enabled = true,
        reconTriggeredOperationBatches = { reconEntry }
      }
    }

    trackStub(stub(GameApi, "ScenEdit_CurrentTime").returns(100))
    -- parseDatetimeToTimestamp returns 50, plus delay 600 => window opens at 650 > 100
    trackStub(stub(Utils, "parseDatetimeToTimestamp").returns(50))
    attachOperation(reconEntry, operation)

    assert.is_false(AtoBuilder.build(makeConfig(), plannerState, {}))
    assert.is_false(operation.executed)
    -- Pre-trigger is a silent skip: the operation stays queued for a later tick
    assert.are.equal(1, #reconEntry.operations)
    assert.stub(logStub).was_not.called()
  end)

  -- ============================================================================
  -- Negative: Target and Aircraft Validation
  -- ============================================================================

  -- Negative: insufficient targets
  it("should skip package with insufficient targets", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/AB/1",
      strikeInterval = 120,
      packages = { makeStrikePackage({
        striker = makeStriker({ unitCount = 2 }),
        target = makeTarget({ minTargetCount = 5 })
      }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    -- Returns only 1 target but minTargetCount = 5
    stubTargets({ "TGT-1" })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    -- No valid packages => no ATO wave inserted, nothing named or registered
    assert.is_false(result)
    assert.is_nil(next(plannerState.air.airTaskingOrder))
    assert.is_nil(next(plannerState.dynamicOperations.generatedOperations.air))
  end)

  -- Negative: insufficient aircraft at base
  it("should skip package when base has insufficient aircraft", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/AB/1",
      isFirstWave = false,
      strikeInterval = 120,
      packages = { makeStrikePackage({
        striker = makeStriker({ unitCount = 4 })
      }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- Base has only 1 aircraft; package requires 4 (below the half-strength threshold of 2)
    stubBases({ ["BASE-1"] = { "AC-1" } })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_false(result)
  end)

  -- ============================================================================
  -- Boundary: Target Count
  -- ============================================================================

  -- Boundary: exactly minTargetCount targets
  it("should accept package when target count exactly equals minTargetCount", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      packages = { makeStrikePackage({ target = makeTarget({ minTargetCount = 3 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    -- Exactly 3 targets = exactly minTargetCount
    stubTargets({ "TGT-1", "TGT-2", "TGT-3" })
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2" } })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    assert.are.equal(1, #plannerState.air.airTaskingOrder["STRIKE/1/DYN-SAT-01"].packages)
  end)

  -- Boundary: target count one below minTargetCount
  it("should reject package when target count is one below minTargetCount", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      packages = { makeStrikePackage({ target = makeTarget({ minTargetCount = 3 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    -- Only 2 targets, minTargetCount = 3
    stubTargets({ "TGT-1", "TGT-2" })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_false(result)
  end)

  -- ============================================================================
  -- Boundary: Aircraft Reservation
  -- ============================================================================

  -- Boundary: aircraft reserved by existing ATO waves are counted
  it("should account for aircraft already reserved by existing ATO waves", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 4 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry }, {
      airTaskingOrder = {
        -- Existing wave already holding 3 aircraft of the same type at BASE-1
        ["EXISTING-WAVE"] = {
          isActivated = true,
          hasLaunched = false,
          packages = {
            {
              hasLaunched = false,
              striker = { baseGUID = "BASE-1", unitCount = 3, unitDBID = 100 }
            }
          }
        }
      }
    })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- Base has 4 free, 3 reserved, needs 4 => 4-3=1 < the half-strength threshold of 2
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2", "AC-3", "AC-4" } })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    -- 4 available - 3 assigned = 1, below half-strength threshold (2) => fail
    assert.is_false(result)
  end)

  -- Boundary: launched wave packages not counted
  it("should not count launched wave packages as reserved", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 3 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry }, {
      airTaskingOrder = {
        -- Launched wave should NOT be counted
        ["LAUNCHED-WAVE"] = {
          isActivated = true,
          hasLaunched = true,
          packages = {
            { hasLaunched = true, striker = { baseGUID = "BASE-1", unitCount = 10, unitDBID = 100 } }
          }
        },
        -- Active but package already launched should NOT be counted
        ["ACTIVE-WAVE"] = {
          isActivated = true,
          hasLaunched = false,
          packages = {
            { hasLaunched = true, striker = { baseGUID = "BASE-1", unitCount = 10, unitDBID = 100 } }
          }
        }
      }
    })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- Base has 4 aircraft available
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2", "AC-3", "AC-4" } })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    -- Launched waves not counted: 4 available - 0 assigned >= 3 required => pass
    assert.is_true(result)
  end)

  -- Boundary: aircraft on missions not counted as available
  it("should not count aircraft already on missions as available", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 4 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- Base has 3 aircraft: AC-1 free, AC-2 on mission, AC-3 wrong DBID => only 1 available
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2", "AC-3" } }, function(guid)
      if guid == "AC-1" then return { dbid = 100, mission = nil } end
      if guid == "AC-2" then return { dbid = 100, mission = "CAP Mission" } end
      if guid == "AC-3" then return { dbid = 999, mission = nil } end
      return nil
    end)

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    -- Only 1 available (AC-1), requires 4 => 1 < half-strength threshold (2) => fail
    assert.is_false(result)
  end)

  -- ============================================================================
  -- Boundary: Base and Structure
  -- ============================================================================

  -- Boundary: base with no embarked aircraft
  it("should return false when base has no embarked aircraft", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 2 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- Base exists but has no embarked aircraft
    trackStub(stub(GameApi, "ScenEdit_GetUnit").returns({
      guid = "BASE-1",
      name = "Empty Air Base",
      embarkedUnits = nil
    }))

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_false(result)
  end)

  -- Boundary: base unit not found
  it("should fail aircraft validation when base unit not found", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      packages = { makeStrikePackage({ striker = makeStriker({ baseGUID = "INVALID-BASE", unitCount = 2 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- Base not found
    trackStub(stub(GameApi, "ScenEdit_GetUnit").returns(nil))

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_false(result)
  end)

  -- Boundary: empty packages array
  it("should return false when template has empty packages", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({ packages = {} })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    -- No valid packages (empty) => no wave inserted
    assert.is_false(result)
  end)

  -- ============================================================================
  -- Boundary: Edge Cases
  -- ============================================================================

  -- Boundary: fixed targets with no objs
  it("should return no targets when fixed target objs is nil", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      -- No filterNames and no objs
      packages = { { striker = makeStriker(), target = { contactAge = 300, minTargetCount = 1 } } }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    -- Fixed path with no objs => empty targets => insufficient
    assert.is_false(result)
  end)

  -- Boundary: unknown dynamic filter function
  it("should handle unknown dynamic filter function gracefully", function()
    local reconEntry = makeReconEntry({ type = "aircraft" })
    local operation = makeAirOperation({
      isFirstWave = false,
      packages = { {
        striker = makeStriker(),
        target = {
          areas = { { "RP-1", "RP-2" } },
          filterNames = { "nonExistentFilter" },
          contactAge = 600,
          minTargetCount = 1
        }
      } }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(2000)
    attachOperation(reconEntry, operation)

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    -- Unknown filter => no targets found => package invalid => false
    assert.is_false(result)
    assert.stub(warnStub).was.called(1)
  end)

  -- ============================================================================
  -- Multi-Base Fallback (baseGUIDCandidates)
  -- ============================================================================

  -- Positive: primary base insufficient, fallback candidate satisfies the role
  it("should fallback to baseGUIDCandidates when primary base is insufficient", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/FALLBACK/1",
      packages = { makeStrikePackage({
        striker = makeStriker({ baseGUIDCandidates = { "BASE-2" }, unitCount = 4 })
      }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- BASE-1 has 1 aircraft (below half-strength threshold of 2); BASE-2 has 4 (full strength)
    stubBases({
      ["BASE-1"] = { "AC-1" },
      ["BASE-2"] = { "AC-3", "AC-4", "AC-5", "AC-6" }
    })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    local wave = plannerState.air.airTaskingOrder["STRIKE/FALLBACK/1/DYN-SAT-01"]
    assert.is_table(wave)
    assert.are.equal(1, #wave.packages)
    -- Resolved baseGUID must be a single string pointing at BASE-2
    assert.are.equal("BASE-2", wave.packages[1].striker.baseGUID)
  end)

  -- Negative: every candidate (primary and fallback) lacks sufficient aircraft
  it("should fail when all baseGUIDCandidates lack sufficient aircraft", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/FALLBACK/2",
      packages = { makeStrikePackage({
        striker = makeStriker({ baseGUIDCandidates = { "BASE-2", "BASE-3" }, unitCount = 4 })
      }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- All three bases have 1 aircraft, none reaches the half-strength threshold of 2
    stubBases({
      ["BASE-1"] = { "AC-1" },
      ["BASE-2"] = { "AC-2" },
      ["BASE-3"] = { "AC-3" }
    })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_false(result)
    -- The rejected package is a detail row, so the rollup counts only the operation
    assert.is_true(hasLogCall(OPERATIONS_LOG_SCOPE, "total=1 skip=1"))
    assert.is_true(hasLogCall(OPERATIONS_LOG_SCOPE, "[SKIP] package=1 role=striker"))
    assert.is_true(hasLogCall(OPERATIONS_LOG_SCOPE, "reason=insufficient_aircraft"))
    -- All three candidates hold 1 free aircraft against a required 4
    assert.is_true(hasLogCall(OPERATIONS_LOG_SCOPE, "available=1 bases=3 required=4"))
  end)

  -- Positive: each role resolves its base independently within the same package
  it("should resolve each role's base independently within a package", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/FALLBACK/3",
      packages = { makeStrikePackage({
        striker = makeStriker({ baseGUIDCandidates = { "BASE-2" }, unitCount = 4 }),
        escort = { baseGUID = "BASE-1", unitCount = 2, unitDBID = 101, weaponDBID = 300 }
      }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- striker(dbid100, need4, half-threshold=2): BASE-1 has 1 (reject) -> falls back to BASE-2 (4)
    -- escort(dbid101, need2, half-threshold=1): BASE-1 has 2 -> resolves on BASE-1
    stubBases({
      ["BASE-1"] = { "S1", "E1", "E2" },
      ["BASE-2"] = { "S2", "S3", "S4", "S5" }
    }, function(guid)
      if guid == "E1" or guid == "E2" then return { dbid = 101, mission = nil } end
      return { dbid = 100, mission = nil }
    end)
    trackStub(stub(GameApi, "Tool_Range").returns(200))
    trackStub(stub(GameApi, "ScenEdit_QueryDB").returns({ ranges = { land = { max = 50 } } }))

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    local wave = plannerState.air.airTaskingOrder["STRIKE/FALLBACK/3/DYN-SAT-01"]
    assert.is_table(wave)
    assert.are.equal("BASE-2", wave.packages[1].striker.baseGUID)
    assert.are.equal("BASE-1", wave.packages[1].escort.baseGUID)
  end)

  -- Positive: a failed package does not retain staged aircraft reservations
  it("should release staged reservations when a later role invalidates the package", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/TRANSACTION/1",
      packages = {
        makeStrikePackage({
          striker = makeStriker({ unitCount = 2 }),
          escort = { baseGUID = "BASE-1", unitCount = 2, unitDBID = 101, weaponDBID = 300 },
          target = makeTarget({ objs = { { baseName = "FIRST", subTypes = { "Radar" } } } })
        }),
        makeStrikePackage({
          striker = makeStriker({ unitCount = 2 }),
          target = makeTarget({ objs = { { baseName = "SECOND", subTypes = { "Radar" } } } })
        })
      }
    })

    local plannerState = makePlannerState({ reconEntry })

    trackStub(stub(GameApi, "ScenEdit_CurrentTime").returns(1000))
    trackStub(stub(Utils, "parseDatetimeToTimestamp").returns(1000))
    attachOperation(reconEntry, operation)
    trackStub(stub(TargetingProcess, "processTargets").invokes(function(_, _, params)
      local targetConfig = params.targetConfig
      return { targetConfig.objs[1].baseName }
    end))
    stubBases({ ["BASE-1"] = { "S1", "S2" } })
    trackStub(stub(GameApi, "Tool_Range").returns(200))
    trackStub(stub(GameApi, "ScenEdit_QueryDB").returns({ ranges = { land = { max = 50 } } }))

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    local wave = plannerState.air.airTaskingOrder["STRIKE/TRANSACTION/1/DYN-SAT-01"]
    assert.are.equal(1, #wave.packages)
    assert.are.equal("SECOND", wave.packages[1].target.list[1])
    assert.are.equal("BASE-1", wave.packages[1].striker.baseGUID)
  end)

  -- Positive: second package in same wave falls back because first package consumed primary
  it("should deduct same-wave bookings so later packages fallback to candidates", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/FALLBACK/4",
      packages = {
        makeStrikePackage({
          striker = makeStriker({ baseGUIDCandidates = { "BASE-2" }, unitCount = 4 }),
          target = makeTarget({ objs = { { baseName = "TAOYUAN", subTypes = { "Runway" } } } })
        }),
        makeStrikePackage({
          striker = makeStriker({ baseGUIDCandidates = { "BASE-2" }, unitCount = 4 })
        })
      }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- BASE-1 has exactly 4 aircraft (one package's worth); BASE-2 has 4 (the second package's fallback)
    stubBases({
      ["BASE-1"] = { "AC-1", "AC-2", "AC-3", "AC-4" },
      ["BASE-2"] = { "AC-5", "AC-6", "AC-7", "AC-8" }
    })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    local wave = plannerState.air.airTaskingOrder["STRIKE/FALLBACK/4/DYN-SAT-01"]
    assert.is_table(wave)
    assert.are.equal(2, #wave.packages)
    assert.are.equal("BASE-1", wave.packages[1].striker.baseGUID)
    assert.are.equal("BASE-2", wave.packages[2].striker.baseGUID)
  end)

  -- Positive: tanker role also resolves baseGUIDCandidates
  it("should fallback tanker to baseGUIDCandidates when primary lacks tankers", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/FALLBACK/TANKER",
      packages = { makeStrikePackage({
        tanker = { baseGUID = "BASE-1", baseGUIDCandidates = { "BASE-2" }, unitCount = 4, unitDBID = 102 }
      }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- BASE-1: 1 striker (dbid 100) + 1 tanker (dbid 102); 1 tanker is below the
    -- half-strength threshold of 2, and the striker booking must not be what decides it
    -- BASE-2: 4 tankers (dbid 102) -> tanker fallback satisfied at full strength
    stubBases({
      ["BASE-1"] = { "AC-S1", "AC-T1" },
      ["BASE-2"] = { "AC-T2", "AC-T3", "AC-T4", "AC-T5" }
    }, function(guid)
      if guid == "AC-S1" then return { dbid = 100, mission = nil } end
      return { dbid = 102, mission = nil }
    end)
    trackStub(stub(GameApi, "ScenEdit_GetReferencePoint").returns(nil))
    trackStub(stub(GameApi, "Tool_Range").returns(200))
    trackStub(stub(GameApi, "ScenEdit_QueryDB").returns({ ranges = { land = { max = 50 } } }))

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    local wave = plannerState.air.airTaskingOrder["STRIKE/FALLBACK/TANKER/DYN-SAT-01"]
    assert.is_table(wave)
    assert.are.equal("BASE-1", wave.packages[1].striker.baseGUID)
    assert.are.equal("BASE-2", wave.packages[1].tanker.baseGUID)
  end)

  -- Positive: jammer role also resolves baseGUIDCandidates
  it("should fallback jammer to baseGUIDCandidates when primary lacks jammers", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/FALLBACK/JAMMER",
      packages = { makeStrikePackage({
        jammer = { baseGUID = "BASE-1", baseGUIDCandidates = { "BASE-2" }, unitCount = 4, unitDBID = 103 }
      }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- BASE-1: 1 striker + 1 jammer; 1 jammer is below the half-strength threshold of 2
    -- BASE-2: 4 jammers -> jammer fallback satisfied at full strength
    stubBases({
      ["BASE-1"] = { "AC-S1", "AC-J1" },
      ["BASE-2"] = { "AC-J2", "AC-J3", "AC-J4", "AC-J5" }
    }, function(guid)
      if guid == "AC-S1" then return { dbid = 100, mission = nil } end
      return { dbid = 103, mission = nil }
    end)
    trackStub(stub(GameApi, "ScenEdit_GetReferencePoint").returns(nil))
    trackStub(stub(GameApi, "Tool_Range").returns(200))
    trackStub(stub(GameApi, "ScenEdit_QueryDB").returns({ ranges = { land = { max = 50 } } }))

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    local wave = plannerState.air.airTaskingOrder["STRIKE/FALLBACK/JAMMER/DYN-SAT-01"]
    assert.is_table(wave)
    assert.are.equal("BASE-1", wave.packages[1].striker.baseGUID)
    assert.are.equal("BASE-2", wave.packages[1].jammer.baseGUID)
  end)

  -- ============================================================================
  -- Partial Package (half-strength dispatch)
  -- ============================================================================

  -- Positive: accept and dispatch at half strength when no base can fill the full count
  it("should dispatch at half strength when only half the required aircraft exist", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/PARTIAL/1",
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 4 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- BASE-1 has exactly 2 of dbid 100 = half of the required 4 -> accepted at half strength
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2" } })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    local wave = plannerState.air.airTaskingOrder["STRIKE/PARTIAL/1/DYN-SAT-01"]
    assert.is_table(wave)
    assert.are.equal("BASE-1", wave.packages[1].striker.baseGUID)
    -- Current behavior: unitCount is NOT rewritten, so it stays at the requested 4
    assert.are.equal(4, wave.packages[1].striker.unitCount)
  end)

  -- Boundary: the threshold comes from config, it is not baked into the validator
  it("should reject a half-strength base when the configured ratio demands full strength", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/PARTIAL/4",
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 4 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })
    local config = makeConfig()
    config.red.air.minimumStrengthRatio = 1

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- 2 of the required 4: enough under the default 0.5, not enough at 1
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2" } })

    assert.is_false(AtoBuilder.build(config, plannerState, {}))
    assert.is_nil(next(plannerState.air.airTaskingOrder))
  end)

  -- Positive: lowering the ratio lets a thinner base through
  it("should accept a base below half strength when the configured ratio allows it", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/PARTIAL/5",
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 4 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })
    local config = makeConfig()
    config.red.air.minimumStrengthRatio = 0.25

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- 1 of the required 4 is below the default 0.5 but clears 0.25
    stubBases({ ["BASE-1"] = { "AC-1" } })

    assert.is_true(AtoBuilder.build(config, plannerState, {}))
    assert.are.equal("BASE-1", plannerState.air.airTaskingOrder["STRIKE/PARTIAL/5/DYN-SAT-01"].packages[1].striker.baseGUID)
  end)

  -- ============================================================================
  -- Template Isolation
  -- ============================================================================

  -- Positive: the persisted template must survive a wave being built from it
  it("should leave the operation template untouched when a wave is built", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/TEMPLATE/1",
      packages = { makeStrikePackage({
        striker = makeStriker({ baseGUIDCandidates = { "BASE-2" }, unitCount = 4 })
      }) }
    })
    local templatePackage = operation.template.packages[1]

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- Forces the striker onto the fallback base, so a leaked write would be visible
    stubBases({
      ["BASE-1"] = { "AC-1" },
      ["BASE-2"] = { "AC-2", "AC-3", "AC-4", "AC-5" }
    })

    assert.is_true(AtoBuilder.build(makeConfig(), plannerState, {}))

    local wave = plannerState.air.airTaskingOrder["STRIKE/TEMPLATE/1/DYN-SAT-01"]
    assert.are.equal("BASE-2", wave.packages[1].striker.baseGUID)
    -- The next wave off this template must still start from the authored base and
    -- an empty target list
    assert.are.equal("BASE-1", templatePackage.striker.baseGUID)
    assert.is_nil(templatePackage.target.list)
  end)

  -- Boundary: an operation that finds no targets must not pay for a template copy
  it("should not copy the template when no package has targets", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      packages = { makeStrikePackage({ target = makeTarget({ minTargetCount = 5 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })
    -- Built before deepCopy is stubbed; makeConfig deep-copies the real config
    local config = makeConfig()

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    local deepCopyStub = trackStub(stub(Utils, "deepCopy").invokes(function(value) return value end))

    assert.is_false(AtoBuilder.build(config, plannerState, {}))

    -- The wave template copy sits behind the target gate; nothing else on this path
    -- copies, so any call at all means it moved back in front of it
    assert.stub(deepCopyStub).was_not.called()
  end)

  -- ============================================================================
  -- Timing Report
  -- ============================================================================

  -- Negative: reconUAV has no package timing, so it must not appear in the report
  it("should not emit timing rows for reconUAV", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/TIMING/1",
      packages = { makeStrikePackage({
        reconUAV = {
          type = "UAV",
          templateId = "BZK005_RECON_1",
          baseGUID = "BASE-9",
          unitDBID = 900,
          course = {},
          speed = 300
        }
      }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2" } })

    assert.is_true(AtoBuilder.build(makeConfig(), plannerState, {}))

    assert.is_true(hasLogCall(TIMING_LOG_SCOPE, "role=striker"))
    -- PackageTiming never schedules reconUAV, so a row for it could only read unknown
    assert.is_false(hasLogCall(TIMING_LOG_SCOPE, "reconUAV"))
    assert.is_false(hasLogCall(TIMING_LOG_SCOPE, "unknown"))
  end)

  -- Boundary: available strictly below the fractional half-strength threshold is rejected
  it("should reject when available aircraft are below the fractional half-strength threshold", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/PARTIAL/2",
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 3 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- required=3 -> threshold is 1.5; 1 available is below it (would wrongly pass if the threshold were floored to 1)
    stubBases({ ["BASE-1"] = { "AC-1" } })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_false(result)
    assert.is_nil(next(plannerState.air.airTaskingOrder))
  end)

  -- Positive: a package accepted at half strength still reserves its base, forcing the next package to fall back
  it("should reserve a half-strength base so a later package falls back to candidates", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/PARTIAL/3",
      packages = {
        makeStrikePackage({
          striker = makeStriker({ baseGUIDCandidates = { "BASE-2" }, unitCount = 4 }),
          target = makeTarget({ objs = { { baseName = "TAOYUAN", subTypes = { "Runway" } } } })
        }),
        makeStrikePackage({
          striker = makeStriker({ baseGUIDCandidates = { "BASE-2" }, unitCount = 4 })
        })
      }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- BASE-1 has 3 (>= half of 4, < full): package 1 is accepted at half strength and reserves BASE-1
    -- BASE-2 has 4 (full strength) so package 2 falls back there
    stubBases({
      ["BASE-1"] = { "AC-1", "AC-2", "AC-3" },
      ["BASE-2"] = { "AC-4", "AC-5", "AC-6", "AC-7" }
    })

    local result = AtoBuilder.build(makeConfig(), plannerState, {})

    assert.is_true(result)
    local wave = plannerState.air.airTaskingOrder["STRIKE/PARTIAL/3/DYN-SAT-01"]
    assert.is_table(wave)
    assert.are.equal(2, #wave.packages)
    -- Package 1 reserved BASE-1 at half strength; package 2 must fall back to BASE-2
    assert.are.equal("BASE-1", wave.packages[1].striker.baseGUID)
    assert.are.equal("BASE-2", wave.packages[2].striker.baseGUID)
  end)

  -- ============================================================================
  -- Per-Airframe Reservations
  -- ============================================================================

  -- Positive: bookings of one airframe type must not consume another type's aircraft
  it("should book each airframe type separately within one package", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/AIRFRAME/1",
      packages = { makeStrikePackage({
        striker = makeStriker({ unitCount = 2 }),
        tanker = { baseGUID = "BASE-1", unitCount = 2, unitDBID = 102 }
      }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- BASE-1 holds exactly what the package asks for: 2 strikers and 2 tankers, all free
    stubBases({ ["BASE-1"] = { "S1", "S2", "T1", "T2" } }, function(guid)
      if guid == "S1" or guid == "S2" then return { dbid = 100, mission = nil } end
      return { dbid = 102, mission = nil }
    end)
    trackStub(stub(GameApi, "ScenEdit_GetReferencePoint").returns(nil))
    trackStub(stub(GameApi, "Tool_Range").returns(200))
    trackStub(stub(GameApi, "ScenEdit_QueryDB").returns({ ranges = { land = { max = 50 } } }))

    assert.is_true(AtoBuilder.build(makeConfig(), plannerState, {}))

    local wave = plannerState.air.airTaskingOrder["STRIKE/AIRFRAME/1/DYN-SAT-01"]
    assert.is_table(wave)
    assert.are.equal("BASE-1", wave.packages[1].striker.baseGUID)
    assert.are.equal("BASE-1", wave.packages[1].tanker.baseGUID)
  end)

  -- Positive: an existing wave's strikers must not make the same base's tankers look busy
  it("should not let an existing wave's strikers block another airframe type", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/AIRFRAME/2",
      packages = { makeStrikePackage({
        striker = makeStriker({ unitCount = 2 }),
        tanker = { baseGUID = "BASE-1", unitCount = 2, unitDBID = 102 }
      }) }
    })

    local plannerState = makePlannerState({ reconEntry }, {
      airTaskingOrder = {
        -- An active wave already holds 3 of the 4 strikers at BASE-1
        ["EXISTING-WAVE"] = {
          isActivated = true,
          hasLaunched = false,
          packages = {
            { hasLaunched = false, striker = { baseGUID = "BASE-1", unitCount = 3, unitDBID = 100 } }
          }
        }
      }
    })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- BASE-1: 4 strikers (3 booked, 1 free -> half strength of the required 2) and
    -- 2 untouched tankers. The striker bookings must not spill onto the tankers.
    stubBases({ ["BASE-1"] = { "S1", "S2", "S3", "S4", "T1", "T2" } }, function(guid)
      if guid == "T1" or guid == "T2" then return { dbid = 102, mission = nil } end
      return { dbid = 100, mission = nil }
    end)
    trackStub(stub(GameApi, "ScenEdit_GetReferencePoint").returns(nil))
    trackStub(stub(GameApi, "Tool_Range").returns(200))
    trackStub(stub(GameApi, "ScenEdit_QueryDB").returns({ ranges = { land = { max = 50 } } }))

    assert.is_true(AtoBuilder.build(makeConfig(), plannerState, {}))

    local wave = plannerState.air.airTaskingOrder["STRIKE/AIRFRAME/2/DYN-SAT-01"]
    assert.are.equal("BASE-1", wave.packages[1].striker.baseGUID)
    assert.are.equal("BASE-1", wave.packages[1].tanker.baseGUID)
  end)

  -- ============================================================================
  -- Free Aircraft Cache
  -- ============================================================================

  -- Positive: one pass reads each base once, however many roles and packages use it
  it("should read a base only once per pass", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/CACHE/1",
      packages = {
        makeStrikePackage({
          striker = makeStriker({ unitCount = 1 }),
          escort = { baseGUID = "BASE-1", unitCount = 1, unitDBID = 101, weaponDBID = 300 },
          target = makeTarget({ objs = { { baseName = "FIRST", subTypes = { "Radar" } } } })
        }),
        makeStrikePackage({
          striker = makeStriker({ unitCount = 1 }),
          escort = { baseGUID = "BASE-1", unitCount = 1, unitDBID = 101, weaponDBID = 300 },
          target = makeTarget({ objs = { { baseName = "SECOND", subTypes = { "Radar" } } } })
        })
      }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    trackStub(stub(TargetingProcess, "processTargets").invokes(function(_, _, params)
      local targetConfig = params.targetConfig
      return { targetConfig.objs[1].baseName }
    end))
    -- 2 packages x 2 roles all draw from BASE-1; without the cache that is 4 reads
    local getUnitStub = stubBases({ ["BASE-1"] = { "S1", "S2", "E1", "E2" } }, function(guid)
      if guid == "E1" or guid == "E2" then return { dbid = 101, mission = nil } end
      return { dbid = 100, mission = nil }
    end)
    trackStub(stub(GameApi, "Tool_Range").returns(200))
    trackStub(stub(GameApi, "ScenEdit_QueryDB").returns({ ranges = { land = { max = 50 } } }))

    assert.is_true(AtoBuilder.build(makeConfig(), plannerState, {}))

    assert.are.equal(1, countBaseReads(getUnitStub, "BASE-1"))
  end)

  -- Boundary: the cache dies with the pass, so a later tick sees aircraft losses
  it("should re-read a base on the next pass", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/CACHE/2",
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 4 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- Short of aircraft, so the operation stays queued and the second tick reprocesses it
    local getUnitStub = stubBases({ ["BASE-1"] = { "AC-1" } })

    AtoBuilder.build(makeConfig(), plannerState, {})
    AtoBuilder.build(makeConfig(), plannerState, {})

    -- A cache that outlived the pass would still read 1; aircraft destroyed between
    -- ticks would then never be noticed.
    assert.are.equal(2, countBaseReads(getUnitStub, "BASE-1"))
  end)

  -- ============================================================================
  -- Observation Window
  -- ============================================================================

  -- Positive: a temporary aircraft shortage keeps the operation queued for a later tick
  it("should keep the operation pending when packages are unavailable inside the window", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/WINDOW/1",
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 4 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    -- Only 1 of the 4 required aircraft is free, below the half-strength threshold
    stubBases({ ["BASE-1"] = { "AC-1" } })

    assert.is_false(AtoBuilder.build(makeConfig(), plannerState, {}))

    assert.are.equal(1, #reconEntry.operations)
    assert.is_false(operation.executed)
    assert.is_true(hasLogCall(OPERATIONS_LOG_SCOPE, "state=observing"))
  end)

  -- Positive: the aircraft come back mid-window and the retried operation launches
  it("should insert the wave when aircraft free up on a later tick inside the window", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({
      name = "STRIKE/WINDOW/2",
      packages = { makeStrikePackage({ striker = makeStriker({ unitCount = 4 }) }) }
    })

    local plannerState = makePlannerState({ reconEntry })

    stubClock(1000)
    attachOperation(reconEntry, operation)
    stubTargets({ "TGT-1" })
    local getUnitStub = trackStub(stub(GameApi, "ScenEdit_GetUnit").invokes(function(guid)
      if guid == "BASE-1" then
        return { guid = guid, embarkedUnits = { Aircraft = { "AC-1" } } }
      end
      return { dbid = 100, mission = nil }
    end))
    -- Tick 1: not enough aircraft, operation stays queued
    assert.is_false(AtoBuilder.build(makeConfig(), plannerState, {}))
    assert.is_false(operation.executed)

    -- Tick 2: the rest of the squadron is back on the ramp
    getUnitStub:revert()
    stubBases({ ["BASE-1"] = { "AC-1", "AC-2", "AC-3", "AC-4" } })

    assert.is_true(AtoBuilder.build(makeConfig(), plannerState, {}))
    assert.is_true(operation.executed)
    assert.is_table(plannerState.air.airTaskingOrder["STRIKE/WINDOW/2/DYN-SAT-01"])
  end)

  -- Negative: the window closes on an operation that never found its packages
  it("should abandon the operation when the observation window expires", function()
    local reconEntry = makeReconEntry()
    local operation = makeAirOperation({ name = "STRIKE/WINDOW/3" })

    local plannerState = makePlannerState({ reconEntry })
    local config = makeConfig()

    trackStub(stub(GameApi, "ScenEdit_CurrentTime")
      .returns(1000 + config.red.recon.observationWindowSec + 1))
    trackStub(stub(Utils, "parseDatetimeToTimestamp").returns(1000))
    attachOperation(reconEntry, operation)

    assert.is_false(AtoBuilder.build(config, plannerState, {}))

    assert.is_nil(next(plannerState.air.airTaskingOrder))
    assert.is_false(operation.executed)
    -- Dropped from the batch, which also closes the emptied batch
    assert.are.equal(0, #reconEntry.operations)
    assert.is_true(reconEntry.executed)
    assert.is_true(hasLogCall(OPERATIONS_LOG_SCOPE, "[WARN]"))
    assert.is_true(hasLogCall(OPERATIONS_LOG_SCOPE, "reason=observation_window_expired"))
    assert.is_true(hasLogCall(OPERATIONS_LOG_SCOPE, "state=abandoned"))
  end)
end)
