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

---Initialize the strike planner state at scenario start
---Builds the persistent target list first, then the recon queue when recon is enabled.
---@param config SBJ__Config
---@param saveData SBJ__SaveData
function StrikePlanner.init(config, saveData)
  local plannerState = PersistentState.strikePlanner(saveData)

  TargetingProcess.findTargets(constants.SIDES.RED, config.red.targetScanning, plannerState.targetlist)

  if plannerState.recon.enabled then
    Recon.initQueue(config.red.recon, plannerState.recon)
  end
end

---Insert dynamic FSEM and ATO operations built from current contacts
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
local function processDynamicOperations(config, plannerState, contacts)
  if not plannerState.dynamicOperations.enabled then return end

  FsemBuilder.build(config, plannerState, contacts)
  AtoBuilder.build(config, plannerState, contacts)
end

---Advance the recon queue, schedule strikes for newly settled entries, and occasionally
---add an extra WZ-8 island sortie
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
local function processRecon(config, plannerState)
  if not plannerState.recon.enabled then return end

  local activationFields = FrontlineRedirect.evaluate(config, plannerState.recon)
  if activationFields then
    Logger.log(constants.TAGS.RECON,
      LogFormat.line("RESUME", LogFormat.merge({ scope = "frontlineRedirect" }, activationFields)))
  end

  for _, entry in ipairs(Recon.processQueue(config.red.recon, plannerState.recon)) do
    OperationScheduler.schedule(config, plannerState, entry)
  end

  if math.random() > config.red.recon.wz8ExtraSortieChance then
    Recon.addEntry(plannerState.recon, config.red.recon.templates.WZ8_RECON_ISLAND)
  end
end

---Advance active FSPs and ATO waves, including any inserted earlier this tick
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
local function processActivePlans(config, plannerState)
  if plannerState.ground.enabled then
    FireSupportPlan.process(config, plannerState)
  end

  if plannerState.air.enabled then
    AirTaskingOrder.process(config, plannerState)
  end
end

---Run one strike planner tick
---Order matters: dynamic plans are inserted before recon settles its queue, and
---execution runs last so plans inserted this tick can start in the same tick.
---@param config SBJ__Config
---@param saveData SBJ__SaveData
function StrikePlanner.process(config, saveData)
  local contacts = GameApi.ScenEdit_GetContacts(constants.SIDES.RED)
  if not contacts then
    Logger.error("contacts is nil")
    return
  end

  local plannerState = PersistentState.strikePlanner(saveData)
  processDynamicOperations(config, plannerState, contacts)
  processRecon(config, plannerState)
  CruiseMissileSalvo.launchLACM(config, plannerState.lacm)
  CruiseMissileSalvo.launchSLCM(config, plannerState.slcm)
  processActivePlans(config, plannerState)
end

---Release a WZ-8 from an H-6N flying a recon entry and hand the entry over to it
---@param reconState SBJ__ReconState
---@param h6n CMO__Unit The H-6N bomber unit to launch from
---@return CMO__Unit|nil # The launched WZ-8, or nil when no entry is flying this H-6N or the launch failed
function StrikePlanner.launchWZ8(reconState, h6n)
  return Recon.launchWZ8(reconState, h6n)
end

---Debug shortcut: jump a recon UAV that just took off past its transit leg
---@param config SBJ__Config
---@param reconState SBJ__ReconState
---@param unit CMO__Unit The aircraft that just took off
function StrikePlanner.skipReconTransit(config, reconState, unit)
  Recon.skipTransit(config.red.recon, reconState, unit)
end

---Insert a UAV reconnaissance entry from a template if no equivalent entry covers the window
---@param reconState SBJ__ReconState
---@param entryTemplate SBJ__ReconUAVTemplate
---@param startTime string|nil Timestamp or datetime string for the start time of the entry
---@return SBJ__ReconUAVEntry|nil # The inserted entry, or nil if no entry was inserted
function StrikePlanner.addReconEntry(reconState, entryTemplate, startTime)
  return Recon.addEntry(reconState, entryTemplate, startTime)
end

---Filter targets by type and base name
---@param targetlist SBJ__TargetEntry[]
---@param queryParams SBJ__TargetQueryEntry[]
---@return string[] # Array of target GUIDs matching query criteria
function StrikePlanner.filterTargetsByTypeAndBase(targetlist, queryParams)
  return TargetingProcess.filterTargetsByTypeAndBase(targetlist, queryParams)
end

---China recon queue, recon-triggered batches, ATO and fire support plan as timeline rows for the edit-mode schedule tab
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
