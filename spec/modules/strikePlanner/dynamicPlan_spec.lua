---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- DynamicPlan Unit Tests
local DynamicPlan = require("src.modules.strikePlanner.dynamicPlan")
local TargetingProcess = require("src.modules.strikePlanner.targetingProcess")
local Recon = require("src.modules.strikePlanner.recon")
local Utils = require("src.utils.utils")
local autoRevert = require("spec.support.autoRevert")

describe("DynamicPlan", function()
  autoRevert(before_each, after_each)

  local BATCH_TIME = "2026-02-14 08:00:00"
  local CURRENT_TIME = Utils.parseDatetimeToTimestamp(BATCH_TIME)
  local NO_TARGETS_REASON = "no_targets"

  local config = { red = { recon = { observationWindowSec = 1800 } } }

  ---Create minimal plannerState with both plan tables, the name registry and the pending batches
  ---@param overrides? table
  ---@return table
  local function makePlannerState(overrides)
    overrides = overrides or {}
    return {
      air = { airTaskingOrder = overrides.airTaskingOrder or {} },
      ground = { fireSupportPlan = overrides.fireSupportPlan or {} },
      recon = { enabled = true, queue = {} },
      dynamicOperations = {
        generatedOperations = overrides.generatedOperations or { air = {}, ground = {} },
        reconTriggeredOperationBatches = {}
      }
    }
  end

  ---Create a target configuration tagged so a processTargets stub can tell entries apart
  ---@param tag string Base name used as the tag
  ---@param minTargetCount integer Required target count
  ---@return table
  local function makeTarget(tag, minTargetCount)
    return { objs = { { baseName = tag } }, contactAge = 300, minTargetCount = minTargetCount }
  end

  ---Stub processTargets to answer per target tag
  ---@param targetsByTag table<string, string[]> Targets returned for each tag
  ---@return luassert.spy
  local function stubTargets(targetsByTag)
    return stub(TargetingProcess, "processTargets").invokes(function(_, _, params)
      return targetsByTag[params.targetConfig.objs[1].baseName] or {}
    end)
  end

  ---Queue one due operation per template in a single batch
  ---@param plannerState table
  ---@param operationType "air"|"ground"
  ---@param templates table[]
  ---@param reconType? string Recon source of the batch, defaults to satellite
  ---@return table[] operations The queued operations
  local function queueOperations(plannerState, operationType, templates, reconType)
    local operations = {}
    for _, template in ipairs(templates) do
      table.insert(operations, { type = operationType, executed = false, template = template })
    end
    table.insert(plannerState.dynamicOperations.reconTriggeredOperationBatches, {
      time = BATCH_TIME,
      type = reconType or "satellite",
      delay = 0,
      executed = false,
      operations = operations
    })
    return operations
  end

  ---Build a plan entry that records the name it was given
  ---@param planName string
  ---@return table
  local function buildPlan(planName)
    return { name = planName, built = true }
  end

  ---Create a builder whose build always succeeds with a plan-recording draft
  ---@param operationType "air"|"ground"
  ---@param overrides? table
  ---@return table builder
  ---@return luassert.spy buildSpy
  local function makeBuilder(operationType, overrides)
    local builder = {
      operationType = operationType,
      currentTime = CURRENT_TIME,
      retryableReasonSet = { [NO_TARGETS_REASON] = true },
      noTargetsReason = NO_TARGETS_REASON,
      noTargetsFields = function(template) return { template = template.name } end,
      build = function()
        return { fields = { built = 1 }, details = { { tag = "OK", fields = { row = 1 } } }, buildPlan = buildPlan }
      end
    }
    if overrides then
      for k, v in pairs(overrides) do builder[k] = v end
    end
    local buildSpy = spy.new(builder.build)
    builder.build = buildSpy
    return builder, buildSpy
  end

  ---Create an air template with one package per target
  ---@param name string
  ---@param targets table[]
  ---@param isFirstWave? boolean
  ---@return table
  local function makeAirTemplate(name, targets, isFirstWave)
    local packages = {}
    for _, target in ipairs(targets) do
      table.insert(packages, { target = target })
    end
    return { name = name, isFirstWave = isFirstWave or false, packages = packages }
  end

  ---Create a ground template with one fire support task per target
  ---@param name string
  ---@param targets table[]
  ---@return table
  local function makeGroundTemplate(name, targets)
    local tasks = {}
    for _, target in ipairs(targets) do
      table.insert(tasks, { target = target })
    end
    return { name = name, isFirstWave = false, fireSupportTasks = tasks }
  end

  ---Count the keys of a table
  ---@param t table
  ---@return integer
  local function countKeys(t)
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    return count
  end

  -- ============================================================================
  -- target qualification
  -- ============================================================================

  describe("target qualification", function()
    it("should hand the builder only the qualified entries of an air template", function()
      local plannerState = makePlannerState()
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/1", {
        makeTarget("FIRST", 1), makeTarget("SECOND", 3), makeTarget("THIRD", 1)
      }, true) })
      stubTargets({ FIRST = { "T1" }, SECOND = { "T2", "T3" }, THIRD = { "T4", "T5" } })
      local builder, buildSpy = makeBuilder("air")

      DynamicPlan.process(config, plannerState, {}, builder)

      assert.spy(buildSpy).was.called(1)
      local targetsByIndex = buildSpy.calls[1].refs[2]
      assert.are.same({ "T1" }, targetsByIndex[1])
      assert.is_nil(targetsByIndex[2])
      assert.are.same({ "T4", "T5" }, targetsByIndex[3])
    end)

    it("should evaluate each fire support task of a ground template", function()
      local plannerState = makePlannerState()
      queueOperations(plannerState, "ground", { makeGroundTemplate("GND/STRIKE/INFRA/ALL/1", {
        makeTarget("FIRST", 2), makeTarget("SECOND", 1)
      }) })
      stubTargets({ FIRST = { "T1" }, SECOND = { "T2" } })
      local builder, buildSpy = makeBuilder("ground")

      DynamicPlan.process(config, plannerState, {}, builder)

      local targetsByIndex = buildSpy.calls[1].refs[2]
      assert.is_nil(targetsByIndex[1])
      assert.are.same({ "T2" }, targetsByIndex[2])
    end)

    it("should pass the entry target config and the template first-wave flag through", function()
      local target = makeTarget("ONLY", 1)
      local plannerState = makePlannerState()
      local contacts = { "CONTACT" }
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/2", { target }, false) })
      local processTargetsStub = stubTargets({ ONLY = { "T1" } })

      DynamicPlan.process(config, plannerState, contacts, makeBuilder("air"))

      local callArgs = processTargetsStub.calls[1].refs
      assert(callArgs)
      assert.are.equal(config, callArgs[1])
      assert.are.equal(plannerState, callArgs[2])
      assert.are.equal(contacts, callArgs[3].contacts)
      assert.are.equal(target, callArgs[3].targetConfig)
      assert.is_false(callArgs[4].isFirstWave)
    end)

    it("should qualify an entry at exactly minTargetCount", function()
      local plannerState = makePlannerState()
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/1", {
        makeTarget("EXACT", 2), makeTarget("SHORT", 2)
      }, true) })
      stubTargets({ EXACT = { "T1", "T2" }, SHORT = { "T3" } })
      local builder, buildSpy = makeBuilder("air")

      DynamicPlan.process(config, plannerState, {}, builder)

      local targetsByIndex = buildSpy.calls[1].refs[2]
      assert.is_table(targetsByIndex[1])
      assert.is_nil(targetsByIndex[2])
    end)

    it("should skip a template with no entries without building", function()
      local plannerState = makePlannerState()
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/1", {}, true) })
      stubTargets({})
      local builder, buildSpy = makeBuilder("air")

      local result = DynamicPlan.process(config, plannerState, {}, builder)

      assert.are.equal("SKIP", result.entries[1].tag)
      assert.spy(buildSpy).was_not.called()
    end)

    it("should hand every entry's tracking requests to Recon.trackTargets", function()
      local plannerState = makePlannerState()
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/1", {
        makeTarget("SHORT", 5), makeTarget("ENOUGH", 1)
      }) })
      local requestsByTag = {
        SHORT = { { platformDBID = 1, target = { guid = "S1" } } },
        ENOUGH = { { platformDBID = 2, target = { guid = "E1" } } },
      }
      stub(TargetingProcess, "processTargets").invokes(function(_, _, params)
        local tag = params.targetConfig.objs[1].baseName
        return { tag }, requestsByTag[tag]
      end)
      local trackTargetsStub = stub(Recon, "trackTargets")
      local builder, buildSpy = makeBuilder("air")

      DynamicPlan.process(config, plannerState, {}, builder)

      assert.spy(buildSpy).was.called(1)
      assert.is_nil(buildSpy.calls[1].refs[2][1])
      assert.stub(trackTargetsStub).was.called(1)
      local callArgs = trackTargetsStub.calls[1].refs
      assert(callArgs)
      assert.are.equal(plannerState.recon, callArgs[1])
      assert.are.same({ requestsByTag.SHORT[1], requestsByTag.ENOUGH[1] }, callArgs[2])
    end)

    it("should not call Recon.trackTargets when no entry requests tracking", function()
      local plannerState = makePlannerState()
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/1", { makeTarget("ONLY", 1) }) })
      stubTargets({ ONLY = { "T1" } })
      local trackTargetsStub = stub(Recon, "trackTargets")

      DynamicPlan.process(config, plannerState, {}, makeBuilder("air"))

      assert.stub(trackTargetsStub).was_not.called()
    end)

    it("should error on an unknown operation type", function()
      local plannerState = makePlannerState()
      table.insert(plannerState.dynamicOperations.reconTriggeredOperationBatches, {
        time = BATCH_TIME,
        type = "satellite",
        delay = 0,
        executed = false,
        operations = { { type = "naval", executed = false, template = { name = "SEA/STRIKE/PORT/1", packages = {} } } }
      })

      assert.has_error(function()
        DynamicPlan.process(config, plannerState, {}, makeBuilder("naval"))
      end)
    end)
  end)

  -- ============================================================================
  -- no qualified entry
  -- ============================================================================

  describe("no qualified entry", function()
    it("should return a retryable SKIP with the builder's reason and fields and leave the plan untouched", function()
      local plannerState = makePlannerState()
      local operations = queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/1", { makeTarget("SHORT", 2) }) })
      stubTargets({ SHORT = { "T1" } })
      local builder, buildSpy = makeBuilder("air")

      local result = DynamicPlan.process(config, plannerState, {}, builder)

      assert.are.equal(1, #result.entries)
      local entry = result.entries[1]
      assert.are.equal("SKIP", entry.tag)
      assert.is_false(entry.outcome.success)
      assert.are.equal(NO_TARGETS_REASON, entry.outcome.reason)
      assert.are.equal(NO_TARGETS_REASON, entry.fields.reason)
      assert.are.equal("AIR/STRIKE/AB/W/1", entry.fields.template)
      assert.are.equal("observing", entry.fields.state)
      assert.spy(buildSpy).was_not.called()
      assert.is_nil(next(plannerState.air.airTaskingOrder))
      assert.is_nil(next(plannerState.dynamicOperations.generatedOperations.air))
      assert.is_false(operations[1].executed)
    end)
  end)

  -- ============================================================================
  -- build outcome
  -- ============================================================================

  describe("build outcome", function()
    local function makeQualifiedState()
      local plannerState = makePlannerState()
      local operations = queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/1", { makeTarget("ONLY", 1) }) })
      stubTargets({ ONLY = { "T1" } })
      return plannerState, operations
    end

    it("should return the builder's failure as the entry outcome and insert nothing", function()
      local plannerState, operations = makeQualifiedState()
      local operation = operations[1]
      local failure = { success = false, tag = "FAIL", reason = "build_failed", fields = { why = "x" } }
      local builder = makeBuilder("air", { build = function() return nil, failure end })

      local result = DynamicPlan.process(config, plannerState, {}, builder)

      assert.are.equal(failure, result.entries[1].outcome)
      assert.are.equal("FAIL", result.entries[1].tag)
      assert.are.equal("build_failed", result.entries[1].fields.reason)
      assert.is_nil(next(plannerState.air.airTaskingOrder))
      assert.is_nil(next(plannerState.dynamicOperations.generatedOperations.air))
      assert.is_nil(operation.planName)
      assert.is_false(operation.executed)
    end)

    it("should hand build a copy so the operation template stays unchanged", function()
      local plannerState, operations = makeQualifiedState()
      local builder = makeBuilder("air", {
        build = function(templateCopy)
          templateCopy.name = "MUTATED"
          templateCopy.packages[1].resolved = true
          return { fields = {}, buildPlan = buildPlan }
        end
      })

      DynamicPlan.process(config, plannerState, {}, builder)

      assert.are.equal("AIR/STRIKE/AB/W/1", operations[1].template.name)
      assert.is_nil(operations[1].template.packages[1].resolved)
      assert.is_table(plannerState.air.airTaskingOrder["AIR/STRIKE/AB/W/1/DYN-SAT-01"])
    end)

    it("should report success with the draft's fields and details and mark the operation executed", function()
      local plannerState, operations = makeQualifiedState()

      local result = DynamicPlan.process(config, plannerState, {}, makeBuilder("air"))

      local entry = result.entries[1]
      local planName = "AIR/STRIKE/AB/W/1/DYN-SAT-01"
      assert.are.equal("OK", entry.tag)
      assert.is_true(entry.outcome.success)
      assert.are.equal(1, entry.fields.built)
      assert.are.equal(planName, entry.outcome.planName)
      assert.are.equal("row", next(entry.outcome.details[1].fields))
      assert.is_true(operations[1].executed)
      assert.are.equal(planName, operations[1].planName)
    end)
  end)

  -- ============================================================================
  -- plan insertion
  -- ============================================================================

  describe("plan insertion", function()
    it("should name, write and register an air wave", function()
      local plannerState = makePlannerState()
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/2", { makeTarget("ONLY", 1) }) })
      stubTargets({ ONLY = { "T1" } })

      local result = DynamicPlan.process(config, plannerState, {}, makeBuilder("air"))

      local planName = result.entries[1].outcome.planName
      assert.are.equal("AIR/STRIKE/AB/W/2/DYN-SAT-01", planName)
      assert.are.equal(planName, plannerState.air.airTaskingOrder[planName].name)
      assert.is_true(plannerState.air.airTaskingOrder[planName].built)
      assert.is_true(plannerState.dynamicOperations.generatedOperations.air[planName])
      assert.is_nil(next(plannerState.ground.fireSupportPlan))
      assert.is_nil(next(plannerState.dynamicOperations.generatedOperations.ground))
    end)

    it("should name, write and register a ground matrix", function()
      local plannerState = makePlannerState()
      queueOperations(plannerState, "ground", { makeGroundTemplate("GND/STRIKE/INFRA/ALL/1", { makeTarget("ONLY", 1) }) })
      stubTargets({ ONLY = { "T1" } })

      local result = DynamicPlan.process(config, plannerState, {}, makeBuilder("ground"))

      local planName = result.entries[1].outcome.planName
      assert.are.equal("GND/STRIKE/INFRA/ALL/1/DYN-SAT-01", planName)
      assert.are.equal(planName, plannerState.ground.fireSupportPlan[planName].name)
      assert.is_true(plannerState.dynamicOperations.generatedOperations.ground[planName])
      assert.is_nil(next(plannerState.air.airTaskingOrder))
    end)

    it("should keep the template wave-stage number recoverable from the generated name", function()
      local plannerState = makePlannerState()
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/2", { makeTarget("ONLY", 1) }) })
      stubTargets({ ONLY = { "T1" } })

      local result = DynamicPlan.process(config, plannerState, {}, makeBuilder("air"))

      assert.are.equal("2", result.entries[1].outcome.planName:match("^AIR/STRIKE/AB/W/(%d+)/DYN"))
    end)

    it("should pass through UAV and SIGINT sources as uppercase in the name", function()
      stubTargets({ ONLY = { "T1" } })
      local airState = makePlannerState()
      queueOperations(airState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/2", { makeTarget("ONLY", 1) }) }, "UAV")
      local groundState = makePlannerState()
      queueOperations(groundState, "ground", { makeGroundTemplate("GND/STRIKE/INFRA/ALL/1", { makeTarget("ONLY", 1) }) }, "SIGINT")

      local airResult = DynamicPlan.process(config, airState, {}, makeBuilder("air"))
      local groundResult = DynamicPlan.process(config, groundState, {}, makeBuilder("ground"))

      assert.are.equal("AIR/STRIKE/AB/W/2/DYN-UAV-01", airResult.entries[1].outcome.planName)
      assert.are.equal("GND/STRIKE/INFRA/ALL/1/DYN-SIGINT-01", groundResult.entries[1].outcome.planName)
    end)

    it("should advance the sequence for each insert of the same template", function()
      local plannerState = makePlannerState()
      local template = makeAirTemplate("AIR/STRIKE/AB/W/2", { makeTarget("ONLY", 1) })
      queueOperations(plannerState, "air", { template, Utils.deepCopy(template) })
      stubTargets({ ONLY = { "T1" } })

      local result = DynamicPlan.process(config, plannerState, {}, makeBuilder("air"))

      assert.are.equal("AIR/STRIKE/AB/W/2/DYN-SAT-01", result.entries[1].outcome.planName)
      assert.are.equal("AIR/STRIKE/AB/W/2/DYN-SAT-02", result.entries[2].outcome.planName)
      assert.is_table(plannerState.air.airTaskingOrder["AIR/STRIKE/AB/W/2/DYN-SAT-01"])
      assert.is_table(plannerState.air.airTaskingOrder["AIR/STRIKE/AB/W/2/DYN-SAT-02"])
    end)

    it("should skip names already in the registry", function()
      local plannerState = makePlannerState({
        generatedOperations = { air = { ["AIR/STRIKE/AB/W/2/DYN-SAT-01"] = true }, ground = {} }
      })
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/2", { makeTarget("ONLY", 1) }) })
      stubTargets({ ONLY = { "T1" } })

      local result = DynamicPlan.process(config, plannerState, {}, makeBuilder("air"))

      assert.are.equal("AIR/STRIKE/AB/W/2/DYN-SAT-02", result.entries[1].outcome.planName)
    end)

    it("should skip names already in the plan table and keep the existing plan", function()
      local existing = { name = "existing" }
      local plannerState = makePlannerState({ fireSupportPlan = { ["GND/STRIKE/INFRA/ALL/1/DYN-SAT-01"] = existing } })
      queueOperations(plannerState, "ground", { makeGroundTemplate("GND/STRIKE/INFRA/ALL/1", { makeTarget("ONLY", 1) }) })
      stubTargets({ ONLY = { "T1" } })

      local result = DynamicPlan.process(config, plannerState, {}, makeBuilder("ground"))

      assert.are.equal("GND/STRIKE/INFRA/ALL/1/DYN-SAT-02", result.entries[1].outcome.planName)
      assert.are.equal(existing, plannerState.ground.fireSupportPlan["GND/STRIKE/INFRA/ALL/1/DYN-SAT-01"])
      assert.are.equal(2, countKeys(plannerState.ground.fireSupportPlan))
    end)

    it("should skip names in both the registry and the plan table", function()
      local plannerState = makePlannerState({
        generatedOperations = { air = { ["AIR/STRIKE/AB/W/2/DYN-SAT-01"] = true }, ground = {} },
        airTaskingOrder = { ["AIR/STRIKE/AB/W/2/DYN-SAT-02"] = { name = "existing" } }
      })
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/2", { makeTarget("ONLY", 1) }) })
      stubTargets({ ONLY = { "T1" } })

      local result = DynamicPlan.process(config, plannerState, {}, makeBuilder("air"))

      assert.are.equal("AIR/STRIKE/AB/W/2/DYN-SAT-03", result.entries[1].outcome.planName)
    end)

    it("should hand buildPlan the same name it reports", function()
      local receivedName
      local plannerState = makePlannerState()
      queueOperations(plannerState, "air", { makeAirTemplate("AIR/STRIKE/AB/W/2", { makeTarget("ONLY", 1) }) })
      stubTargets({ ONLY = { "T1" } })
      local builder = makeBuilder("air", {
        build = function()
          return {
            fields = {},
            buildPlan = function(name)
              receivedName = name
              return { name = name }
            end
          }
        end
      })

      local result = DynamicPlan.process(config, plannerState, {}, builder)

      assert.are.equal(result.entries[1].outcome.planName, receivedName)
    end)
  end)
end)
