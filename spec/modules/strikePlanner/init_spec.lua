---@diagnostic disable: need-check-nil, assign-type-mismatch, cast-local-type, param-type-mismatch, inject-field
-- StrikePlanner Init Unit Tests
local StrikePlanner = require("src.modules.strikePlanner.init")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local AirTaskingOrder = require("src.modules.strikePlanner.airTaskingOrder")
local AtoBuilder = require("src.modules.strikePlanner.atoBuilder")
local FsemBuilder = require("src.modules.strikePlanner.fsemBuilder")
local FireSupportPlan = require("src.modules.strikePlanner.fireSupportPlan")
local FrontlineRedirect = require("src.modules.strikePlanner.frontlineRedirect")
local OperationScheduler = require("src.modules.strikePlanner.operationScheduler")
local Recon = require("src.modules.strikePlanner.recon")
local TargetingProcess = require("src.modules.strikePlanner.targetingProcess")
local AttackManager = require("src.modules.attackManager")
local Logger = require("src.utils.logger")
local PersistentState = require("src.core.persistentState")
local constants = require("src.core.constants")
local autoRevert = require("spec.support.autoRevert")

describe("StrikePlanner", function()
  autoRevert(before_each, after_each)

  -- ============================================================================
  -- Shared mock data builders
  -- ============================================================================

  ---Build a config fixture covering every slice the strike planner reads.
  ---@return table
  local function makeConfig()
    return {
      red = {
        targetScanning = { scan = true },
        recon = {
          queue = {},
          templates = { WZ8_RECON_ISLAND = { id = "WZ8_RECON_ISLAND" } },
          wz8ExtraSortieChance = 0.5,
        },
        triggers = {
          launchLACM = { startTime = "LACM_START" },
          launchSLCM = { startTime = "SLCM_START" },
        },
        surface = {
          lacm = { weaponDBID = 101, salvoQty = 5, csg = { groupName = "CSG" }, targetlist = { "LACM-TGT" } },
        },
        subSurface = {
          slcm = {
            weaponDBID = 202,
            salvoQty = 8,
            targetlist = { "SLCM-TGT" },
            submarines = { ["SUB-1"] = { name = "SUB-1" } },
          },
        },
      },
    }
  end

  ---Initialize the planner over save data that resolves to the given planner state
  ---@param config table
  ---@param plannerState table
  local function runInit(config, plannerState)
    local saveData = {}
    stub(PersistentState, "strikePlanner").returns(plannerState)
    StrikePlanner.init(config, saveData)
  end

  ---Run one planner tick over save data that resolves to the given planner state and contacts
  ---@param config table
  ---@param plannerState table
  ---@param contacts table[]|nil
  local function runProcess(config, plannerState, contacts)
    local saveData = {}
    stub(PersistentState, "strikePlanner").returns(plannerState)
    stub(GameApi, "ScenEdit_GetContacts").returns(contacts)
    StrikePlanner.process(config, saveData)
  end

  ---Build a plannerState fixture with every strike planner phase disabled.
  ---@param overrides? { dynamicOperations?: boolean, recon?: boolean, lacm?: boolean, slcm?: boolean, ground?: boolean, air?: boolean }
  ---@return table
  local function makePlannerState(overrides)
    overrides = overrides or {}
    return {
      targetlist = {},
      transmissions = {},
      dynamicOperations = { enabled = overrides.dynamicOperations == true, reconTriggeredOperationBatches = {} },
      recon = { enabled = overrides.recon == true, queue = {} },
      lacm = { isOnStation = overrides.lacm == true, hasLaunched = false },
      slcm = { enabled = overrides.slcm == true, hasLaunched = false },
      fireSupportOnHold = false,
      ground = { enabled = overrides.ground == true },
      air = { enabled = overrides.air == true },
    }
  end

  ---Build a submarine unit sitting at a fixed position with one waypoint ahead.
  ---@return table
  local function makeSubmarine()
    return { latitude = 24.0, longitude = 120.0, course = { { latitude = 24.5, longitude = 120.5 } } }
  end

  ---Stub GameApi.ScenEdit_GetUnit with a selector -> unit map.
  ---@param map table<string, table|nil>
  local function stubGetUnit(map)
    stub(GameApi, "ScenEdit_GetUnit").invokes(function(selector)
      return map[selector]
    end)
  end

  ---Stub the CSG with one Type 055 and one other ship.
  local function stubCsg()
    stubGetUnit({
      CSG = { group = { unitlist = { "SHIP-055", "SHIP-OTHER" } } },
      ["SHIP-055"] = { guid = "SHIP-055", name = "Nanchang", dbid = constants.PLATFORMS.TYPE_055 },
      ["SHIP-OTHER"] = { guid = "SHIP-OTHER", dbid = -1 },
    })
  end

  ---Stub GameUtils.isAfterStartTime so only the listed start times have passed.
  ---@param passed table<string, boolean>
  local function stubStartTimesPassed(passed)
    stub(GameUtils, "isAfterStartTime").invokes(function(startTime)
      return passed[startTime] == true
    end)
  end

  -- ============================================================================
  -- init
  -- ============================================================================

  describe("init", function()
    ---@type luassert.spy
    local findTargetsStub
    ---@type luassert.spy
    local initQueueStub

    before_each(function()
      findTargetsStub = stub(TargetingProcess, "findTargets")
      initQueueStub = stub(Recon, "initQueue")
    end)

    it("should build the target list against the enemy side", function()
      local config = makeConfig()
      local plannerState = makePlannerState()

      runInit(config, plannerState)

      assert.stub(findTargetsStub).was.called_with(constants.SIDES.RED, config.red.targetScanning,
        plannerState.targetlist)
    end)

    it("should build the recon queue when recon is enabled", function()
      local config = makeConfig()
      local plannerState = makePlannerState({ recon = true })

      runInit(config, plannerState)

      assert.stub(initQueueStub).was.called_with(config.red.recon, plannerState.recon)
    end)

    it("should skip the recon queue when recon is disabled", function()
      runInit(makeConfig(), makePlannerState())

      assert.stub(initQueueStub).was_not.called()
    end)
  end)

  -- ============================================================================
  -- process
  -- ============================================================================

  describe("process", function()
    -- ============================================================================
    -- Dynamic operations
    -- ============================================================================

    describe("dynamic operations", function()
      ---@type luassert.spy
      local fsemBuildStub
      ---@type luassert.spy
      local atoBuildStub

      before_each(function()
        fsemBuildStub = stub(FsemBuilder, "build")
        atoBuildStub = stub(AtoBuilder, "build")
      end)

      it("should pass contacts to both builders", function()
        local config = makeConfig()
        local plannerState = makePlannerState({ dynamicOperations = true })
        local contacts = { { guid = "C-1" } }

        runProcess(config, plannerState, contacts)

        assert.stub(fsemBuildStub).was.called_with(config, plannerState, contacts)
        assert.stub(atoBuildStub).was.called_with(config, plannerState, contacts)
      end)

      it("should skip both builders when contacts are unavailable", function()
        stub(Logger, "error")

        runProcess(makeConfig(), makePlannerState({ dynamicOperations = true }), nil)

        assert.stub(fsemBuildStub).was_not.called()
        assert.stub(atoBuildStub).was_not.called()
      end)

      it("should skip both builders when dynamic operations are disabled", function()
        runProcess(makeConfig(), makePlannerState(), {})

        assert.stub(fsemBuildStub).was_not.called()
        assert.stub(atoBuildStub).was_not.called()
      end)
    end)

    -- ============================================================================
    -- Recon
    -- ============================================================================

    describe("recon", function()
      ---@type luassert.spy
      local processQueueStub
      ---@type luassert.spy
      local addEntryStub

      before_each(function()
        processQueueStub = stub(Recon, "processQueue").returns({})
        addEntryStub = stub(Recon, "addEntry")
      end)

      it("should schedule strikes for each entry recon settled this tick", function()
        stub(math, "random").returns(0)
        local config = makeConfig()
        local plannerState = makePlannerState({ recon = true })
        local firstEntry, secondEntry = { type = "satellite" }, { type = "UAV" }
        processQueueStub.returns({ firstEntry, secondEntry })
        local scheduleStub = stub(OperationScheduler, "schedule")

        runProcess(config, plannerState, {})

        assert.stub(processQueueStub).was.called_with(config.red.recon, plannerState.recon)
        assert.stub(scheduleStub).was.called(2)
        assert.stub(scheduleStub).was.called_with(config, plannerState, firstEntry)
        assert.stub(scheduleStub).was.called_with(config, plannerState, secondEntry)
      end)

      it("should log a RESUME row when frontline redirect activates", function()
        stub(math, "random").returns(0)
        stub(FrontlineRedirect, "evaluate").returns({ action = "activate", reason = "attrition_threshold_reached" })
        local logStub = stub(Logger, "log")

        runProcess(makeConfig(), makePlannerState({ recon = true }), {})

        local logged = false
        for _, call in ipairs(logStub.calls) do
          if call.vals[1] == constants.TAGS.RECON
              and call.vals[2]:find("%[RESUME%].*scope=frontlineRedirect.*reason=attrition_threshold_reached") then
            logged = true
          end
        end
        assert.is_true(logged)
      end)

      it("should schedule the extra WZ-8 sortie when the roll passes", function()
        stub(math, "random").returns(0.9)
        local config = makeConfig()
        local plannerState = makePlannerState({ recon = true })

        runProcess(config, plannerState, {})

        assert.stub(addEntryStub).was.called_with(plannerState.recon, config.red.recon.templates.WZ8_RECON_ISLAND)
      end)

      it("should not schedule the extra WZ-8 sortie when the roll fails", function()
        stub(math, "random").returns(0.1)

        runProcess(makeConfig(), makePlannerState({ recon = true }), {})

        assert.stub(addEntryStub).was_not.called()
      end)

      it("should skip recon entirely when recon is disabled", function()
        runProcess(makeConfig(), makePlannerState(), {})

        assert.stub(processQueueStub).was_not.called()
      end)

      it("should not schedule the extra WZ-8 sortie when the roll equals the chance", function()
        stub(math, "random").returns(0.5)

        runProcess(makeConfig(), makePlannerState({ recon = true }), {})

        assert.stub(addEntryStub).was_not.called()
      end)
    end)

    -- ============================================================================
    -- LACM salvo
    -- ============================================================================

    describe("LACM salvo", function()
      ---@type luassert.spy
      local attackContactsStub

      before_each(function()
        attackContactsStub = stub(AttackManager, "attackContacts")
      end)

      it("should fire the salvo from Type 055s only", function()
        stubCsg()
        stubStartTimesPassed({ LACM_START = true })
        local config = makeConfig()

        runProcess(config, makePlannerState({ lacm = true }), {})

        assert.stub(attackContactsStub).was.called_with({
          contacts = config.red.surface.lacm.targetlist,
          qty = 5,
          attackingUnits = { { name = "Nanchang" } },
          weaponDBID = 101,
        })
      end)

      it("should mark the salvo as launched after firing", function()
        stubCsg()
        stubStartTimesPassed({ LACM_START = true })
        local plannerState = makePlannerState({ lacm = true })

        runProcess(makeConfig(), plannerState, {})

        assert.is_true(plannerState.lacm.hasLaunched)
      end)

      it("should not fire again once the salvo has launched", function()
        stubCsg()
        stubStartTimesPassed({ LACM_START = true })
        local plannerState = makePlannerState({ lacm = true })
        plannerState.lacm.hasLaunched = true

        runProcess(makeConfig(), plannerState, {})

        assert.stub(attackContactsStub).was_not.called()
      end)

      it("should hold the salvo before its start time", function()
        stubStartTimesPassed({})

        runProcess(makeConfig(), makePlannerState({ lacm = true }), {})

        assert.stub(attackContactsStub).was_not.called()
      end)

      it("should skip CSG members that no longer exist", function()
        stubGetUnit({
          CSG = { group = { unitlist = { "SHIP-GONE", "SHIP-055" } } },
          ["SHIP-055"] = { guid = "SHIP-055", name = "Nanchang", dbid = constants.PLATFORMS.TYPE_055 },
        })
        stubStartTimesPassed({ LACM_START = true })

        runProcess(makeConfig(), makePlannerState({ lacm = true }), {})

        assert.are.same({ { name = "Nanchang" } }, attackContactsStub.calls[1].vals[1].attackingUnits)
      end)
    end)

    -- ============================================================================
    -- SLCM salvo
    -- ============================================================================

    describe("SLCM salvo", function()
      ---@type luassert.spy
      local attackContactsStub

      before_each(function()
        attackContactsStub = stub(AttackManager, "attackContacts")
      end)

      it("should set the submarine course to launch depth", function()
        local submarine = makeSubmarine()
        stubGetUnit({ ["SUB-1"] = submarine })
        stubStartTimesPassed({ SLCM_START = true })

        runProcess(makeConfig(), makePlannerState({ slcm = true }), {})

        assert.are.same({
          { latitude = 24.0, longitude = 120.0, presetDepth = 2 },
          { latitude = 24.5, longitude = 120.5, presetDepth = 2 },
        }, submarine.course)
      end)

      it("should fire the salvo from the configured submarines", function()
        stubGetUnit({ ["SUB-1"] = makeSubmarine() })
        stubStartTimesPassed({ SLCM_START = true })
        local config = makeConfig()

        runProcess(config, makePlannerState({ slcm = true }), {})

        assert.stub(attackContactsStub).was.called_with({
          contacts = config.red.subSurface.slcm.targetlist,
          qty = 8,
          attackingUnits = { { name = "SUB-1" } },
          weaponDBID = 202,
        })
      end)

      it("should fire only once", function()
        stubGetUnit({ ["SUB-1"] = makeSubmarine() })
        stubStartTimesPassed({ SLCM_START = true })
        local plannerState = makePlannerState({ slcm = true })

        runProcess(makeConfig(), plannerState, {})
        runProcess(makeConfig(), plannerState, {})

        assert.stub(attackContactsStub).was.called(1)
      end)

      it("should hold the salvo before its start time", function()
        stubStartTimesPassed({ LACM_START = true })

        runProcess(makeConfig(), makePlannerState({ slcm = true }), {})

        assert.stub(attackContactsStub).was_not.called()
      end)

      it("should fire from the remaining submarines when one no longer exists", function()
        local config = makeConfig()
        config.red.subSurface.slcm.submarines["SUB-GONE"] = { name = "SUB-GONE" }
        stubGetUnit({ ["SUB-1"] = makeSubmarine() })
        stubStartTimesPassed({ SLCM_START = true })

        runProcess(config, makePlannerState({ slcm = true }), {})

        assert.are.same({ { name = "SUB-1" } }, attackContactsStub.calls[1].vals[1].attackingUnits)
      end)
    end)

    -- ============================================================================
    -- Active plans
    -- ============================================================================

    describe("active plans", function()
      ---@type luassert.spy
      local fireSupportProcessStub
      ---@type luassert.spy
      local atoProcessStub

      before_each(function()
        fireSupportProcessStub = stub(FireSupportPlan, "process")
        atoProcessStub = stub(AirTaskingOrder, "process")
      end)

      it("should advance fire support plans when ground is enabled", function()
        local config = makeConfig()
        local plannerState = makePlannerState({ ground = true })

        runProcess(config, plannerState, {})

        assert.stub(fireSupportProcessStub).was.called_with(config, plannerState)
      end)

      it("should advance ATO waves when air is enabled", function()
        local config = makeConfig()
        local plannerState = makePlannerState({ air = true })

        runProcess(config, plannerState, {})

        assert.stub(atoProcessStub).was.called_with(config, plannerState)
      end)

      it("should skip fire support plans when ground is disabled", function()
        runProcess(makeConfig(), makePlannerState({ air = true }), {})

        assert.stub(fireSupportProcessStub).was_not.called()
      end)

      it("should skip ATO waves when air is disabled", function()
        runProcess(makeConfig(), makePlannerState({ ground = true }), {})

        assert.stub(atoProcessStub).was_not.called()
      end)
    end)

    -- ============================================================================
    -- Phase order
    -- ============================================================================

    describe("phase order", function()
      it("should run builders, recon and its scheduling, salvos, then active plans in order", function()
        local order = {}
        local function record(label)
          return function() table.insert(order, label) end
        end
        stub(FsemBuilder, "build").invokes(record("fsem"))
        stub(AtoBuilder, "build").invokes(record("ato"))
        stub(FrontlineRedirect, "evaluate").invokes(record("redirect"))
        stub(Recon, "processQueue").invokes(function()
          record("recon")()
          return { { type = "satellite" } }
        end)
        stub(OperationScheduler, "schedule").invokes(record("schedule"))
        stub(Recon, "addEntry").invokes(record("wz8"))
        stub(AttackManager, "attackContacts").invokes(function(args)
          table.insert(order, args.weaponDBID == 101 and "lacm" or "slcm")
        end)
        stub(FireSupportPlan, "process").invokes(record("fsp"))
        stub(AirTaskingOrder, "process").invokes(record("atoWaves"))
        stub(math, "random").returns(0.9)
        stubCsg()
        stubStartTimesPassed({ LACM_START = true, SLCM_START = true })
        local plannerState = makePlannerState({
          dynamicOperations = true, recon = true, lacm = true, slcm = true, ground = true, air = true,
        })

        runProcess(makeConfig(), plannerState, {})

        assert.are.same({ "fsem", "ato", "redirect", "recon", "schedule", "wz8", "lacm", "slcm", "fsp", "atoWaves" }, order)
      end)
    end)
  end)
end)
