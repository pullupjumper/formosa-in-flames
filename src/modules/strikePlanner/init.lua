local AirTaskingOrder = require("src.modules.strikePlanner.airTaskingOrder")
local AtoBuilder = require("src.modules.strikePlanner.atoBuilder")
local CruiseMissileSalvo = require("src.modules.strikePlanner.cruiseMissileSalvo")
local FsemBuilder = require("src.modules.strikePlanner.fsemBuilder")
local FireSupportPlan = require("src.modules.strikePlanner.fireSupportPlan")
local FrontlineRedirect = require("src.modules.strikePlanner.frontlineRedirect")
local OperationScheduler = require("src.modules.strikePlanner.operationScheduler")
local Recon = require("src.modules.strikePlanner.recon")
local ScheduleView = require("src.modules.strikePlanner.scheduleView")
local TargetingProcess = require("src.modules.strikePlanner.targetingProcess")
local GameApi = require("src.utils.gameApi")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")
local PersistentState = require("src.core.persistentState")
local constants = require("src.core.constants")

local StrikePlanner = {}

---@param config SBJ__Config
---@param saveData SBJ__SaveData
function StrikePlanner.init(config, saveData)
  local plannerState = PersistentState.strikePlanner(saveData)

  TargetingProcess.findTargets(constants.SIDES.RED, config.red.targetScanning, plannerState.targetlist)

  if plannerState.recon.enabled then
    Recon.initQueue(config.red.recon, plannerState.recon)
  end
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
local function buildPlansFromQueuedBatches(config, plannerState, contacts)
  if not plannerState.dynamicOperations.enabled then
    return
  end

  FsemBuilder.build(config, plannerState, contacts)
  AtoBuilder.build(config, plannerState, contacts)
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@return SBJ__ReconQueueEntry[] # Entries completed for the first time this tick
local function advanceRecon(config, plannerState)
  local activationFields = FrontlineRedirect.evaluate(config, plannerState.recon)
  if activationFields then
    Logger.log(constants.TAGS.RECON,
      LogFormat.line("RESUME", LogFormat.merge({ scope = "frontlineRedirect" }, activationFields)))
  end

  return Recon.processQueue(config.red.recon, plannerState.recon)
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param completedReconEntries SBJ__ReconQueueEntry[]
local function scheduleNextTickBatches(config, plannerState, completedReconEntries)
  for _, entry in ipairs(completedReconEntries) do
    OperationScheduler.schedule(config, plannerState, entry)
  end
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
local function rollExtraWZ8Sortie(config, plannerState)
  if math.random() > config.red.recon.wz8ExtraSortieChance then
    Recon.addEntry(plannerState.recon, config.red.recon.templates.WZ8_RECON_ISLAND)
  end
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
local function executeActivePlans(config, plannerState)
  CruiseMissileSalvo.launchLACM(config, plannerState.lacm)
  CruiseMissileSalvo.launchSLCM(config, plannerState.slcm)

  if plannerState.ground.enabled then
    FireSupportPlan.process(config, plannerState)
  end

  if plannerState.air.enabled then
    AirTaskingOrder.process(config, plannerState)
  end
end

---@param config SBJ__Config
---@param saveData SBJ__SaveData
function StrikePlanner.process(config, saveData)
  local contacts = GameApi.ScenEdit_GetContacts(constants.SIDES.RED)
  if not contacts then
    Logger.error(LogFormat.line("FAIL", { scope = "strikePlanner", reason = "contacts_unavailable" }))
    return
  end

  local plannerState = PersistentState.strikePlanner(saveData)

  buildPlansFromQueuedBatches(config, plannerState, contacts)

  if plannerState.recon.enabled then
    local completedReconEntries = advanceRecon(config, plannerState)
    scheduleNextTickBatches(config, plannerState, completedReconEntries)
    rollExtraWZ8Sortie(config, plannerState)
  end

  executeActivePlans(config, plannerState)
end

---@param reconState SBJ__ReconState
---@param h6n CMO__Unit
---@return CMO__Unit|nil # nil when no active entry matches h6n or launch failed
function StrikePlanner.launchWZ8(reconState, h6n)
  return Recon.launchWZ8(reconState, h6n)
end

---@param config SBJ__Config
---@param reconState SBJ__ReconState
---@param unit CMO__Unit
function StrikePlanner.skipReconTransit(config, reconState, unit)
  Recon.skipTransit(config.red.recon, reconState, unit)
end

---@param reconState SBJ__ReconState
---@param entryTemplate SBJ__ReconUAVTemplate
---@param startTime string|nil
---@return SBJ__ReconUAVEntry|nil # nil if skipped
function StrikePlanner.addReconEntry(reconState, entryTemplate, startTime)
  return Recon.addEntry(reconState, entryTemplate, startTime)
end

---@param targetlist SBJ__TargetEntry[]
---@param queryParams SBJ__TargetQueryEntry[]
---@return string[] # Matching target GUIDs
function StrikePlanner.filterTargetsByTypeAndBase(targetlist, queryParams)
  return TargetingProcess.filterTargetsByTypeAndBase(targetlist, queryParams)
end

---@param config SBJ__Config
---@param saveData SBJ__SaveData
---@return SBJ__ScheduleDebugData
function StrikePlanner.buildScheduleDebugData(config, saveData)
  local plannerState = PersistentState.strikePlanner(saveData)

  return ScheduleView.build({
    reconQueue = plannerState.recon.queue,
    operationBatches = plannerState.dynamicOperations.reconTriggeredOperationBatches,
    windowSec = config.red.recon.observationWindowSec,
    airTaskingOrder = plannerState.air.airTaskingOrder,
    fireSupportPlan = plannerState.ground.fireSupportPlan,
    generatedOperations = plannerState.dynamicOperations.generatedOperations,
    currentTime = GameApi.ScenEdit_CurrentTime(),
  })
end

return StrikePlanner
