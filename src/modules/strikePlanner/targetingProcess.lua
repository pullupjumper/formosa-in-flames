local GameApi = require("src.utils.gameApi")
local Utils = require("src.utils.utils")
local Logger = require("src.utils.logger")
local LogFormat = require("src.utils.logFormat")
local constants = require("src.core.constants")

local TargetingProcess = {}

-- ============================================================================
-- Constants
-- ============================================================================

local TARGET_CATEGORY = {
  AIRFIELD = "Airfield",
  PORT = "Port",
  ISR = "ISR",
  SAM = "SAM",
  ASM = "ASM",
  C2 = "C2",
}

local SAM_SENSOR_DBIDS = {
  [constants.SENSORS.TK3_LONG_MOUNTAIN] = true,
  [constants.SENSORS.TK3_LONG_WHITE_2] = true,
  [constants.SENSORS.TK2_CS_MPG25] = true,
  [constants.SENSORS.PAC3_MPQ65] = true,
  [constants.SENSORS.TC2_CS_MPQ90] = true,
  [constants.SENSORS.TPS_43F] = true,
}

local AEW_SENSOR_DBIDS = {
  [constants.SENSORS.P3C_SEAVUE] = true,
  [constants.SENSORS.E2K_APS145] = true,
}

local C2_PATTERNS = { "ROCC", "TAAOC" }

local BDA_STATUS = {
  HEAVY_DAMAGE = "Heavy damage",
}

local AIRFIELD_PATTERN_KEYS = {
  "runwayPattern", "taxiwayPattern", "shelterPattern", "hangarPattern",
  "tarmacPattern", "helipadPattern", "ammoBunkerPattern", "ammoRevetmentPattern",
}

local STANDALONE_TARGET_RULES = {
  { patternKey = "radar", subKey = "radarPattern",    category = TARGET_CATEGORY.ISR },
  { patternKey = "sam",   subKey = "skyBowPattern",   category = TARGET_CATEGORY.SAM },
  { patternKey = "asm",   subKey = "asmPattern",      category = TARGET_CATEGORY.ASM },
  { patternKey = "c2",    subKey = "hengshanPattern", category = TARGET_CATEGORY.C2 },
}

local RECON_TRACKING_CONFIG = {
  findNavalTargets = {
    platformDBID = constants.PLATFORMS.WZ8,
    getTarget = function(params, targetGUIDs)
      for _, contact in ipairs(params.contacts) do
        if contact.guid == targetGUIDs[1] then
          return contact
        end
      end

      return nil
    end,
  },
  findRadioDirection = {
    platformDBID = constants.PLATFORMS.BZK005,
    getTarget = function(params, targetGUIDs)
      return GameApi.ScenEdit_GetContact(constants.SIDES.RED, targetGUIDs[1])
    end,
  },
}

-- ============================================================================
-- Contact Type Matching
-- ============================================================================

---@param location CMO__Location|nil
---@param guid string
---@param threshold number Nautical miles
---@return boolean # True if contact is within threshold
local function isNearby(location, guid, threshold)
  if not location then
    return false
  end

  local distance = GameApi.Tool_Range(location, guid)
  if not distance then
    return false
  end

  return distance <= threshold
end

---Remove all elements from list in place so holders of the persisted table see the change
---@param list any[]
local function removeAll(list)
  for i = #list, 1, -1 do
    list[i] = nil
  end
end

---@param description string
---@param patterns table<string, string>
---@param keys string[]
---@return boolean # True if description matches at least one pattern
local function matchesAnyPattern(description, patterns, keys)
  for _, key in ipairs(keys) do
    if string.find(description, patterns[key]) then
      return true
    end
  end

  return false
end

---@param contacts CMO__Contact[]
---@param locationNames string[]
---@return table<string, CMO__Location> # Location coordinates keyed by name
local function buildLocationMap(contacts, locationNames)
  local locationMap = {}

  for _, contact in ipairs(contacts) do
    for _, name in ipairs(locationNames) do
      if string.find(contact.type_description, name) then
        locationMap[name] = { latitude = contact.latitude, longitude = contact.longitude }
        break
      end
    end
  end

  return locationMap
end

---@param contact CMO__Contact
---@param baseLocationMap table<string, CMO__Location>
---@param threshold number Nautical miles
---@param patterns SBJ__AirfieldPatternConfig
---@return SBJ__TargetEntry|nil # nil when contact is not a nearby airfield facility
local function findAirfieldTarget(contact, baseLocationMap, threshold, patterns)
  if not matchesAnyPattern(contact.type_description, patterns, AIRFIELD_PATTERN_KEYS) then
    return nil
  end

  for baseName, location in pairs(baseLocationMap) do
    if isNearby(location, contact.guid, threshold) then
      return {
        name = baseName .. "/" .. contact.type_description,
        guid = contact.guid,
        category = TARGET_CATEGORY.AIRFIELD,
        subType = contact.type_description,
      }
    end
  end

  return nil
end

---@param contact CMO__Contact
---@param portLocationMap table<string, CMO__Location>
---@param threshold number Nautical miles
---@param patterns SBJ__PortPatternConfig
---@return SBJ__TargetEntry|nil # nil when contact is not a nearby port facility
local function findPortTarget(contact, portLocationMap, threshold, patterns)
  if string.find(contact.type_description, patterns.pierPattern) then
    for portName, location in pairs(portLocationMap) do
      if isNearby(location, contact.guid, threshold) then
        return {
          name = portName .. "/" .. contact.type_description,
          guid = contact.guid,
          category = TARGET_CATEGORY.PORT,
          subType = contact.type_description,
        }
      end
    end
  end

  return nil
end

---@param description string
---@param guid string
---@param patterns SBJ__TargetCategoryPatternConfig
---@return SBJ__TargetEntry|nil # nil when description matches no standalone rule
local function findStandaloneTarget(description, guid, patterns)
  for _, rule in ipairs(STANDALONE_TARGET_RULES) do
    if string.find(description, patterns[rule.patternKey][rule.subKey]) then
      return {
        name = description,
        guid = guid,
        category = rule.category,
        subType = description,
      }
    end
  end

  return nil
end

-- ============================================================================
-- Target Scanning
-- ============================================================================

---@param sideName string
---@param scanConfig SBJ__TargetScanningConfig
---@param targetlist SBJ__TargetEntry[]
function TargetingProcess.findTargets(sideName, scanConfig, targetlist)
  local contacts = GameApi.ScenEdit_GetContacts(sideName)
  if not contacts then
    Logger.warn(LogFormat.line("WARN", { side = sideName, reason = "contacts_unavailable" }))
    removeAll(targetlist)

    return
  end

  local threshold = scanConfig.distanceThreshold

  local baseLocationMap = buildLocationMap(contacts, scanConfig.blueAirBases)
  local portLocationMap = buildLocationMap(contacts, scanConfig.bluePorts)

  removeAll(targetlist)

  local categories = scanConfig.targetCategories
  for _, contact in ipairs(contacts) do
    local target = findAirfieldTarget(contact, baseLocationMap, threshold, categories.airfield) or
        findPortTarget(contact, portLocationMap, threshold, categories.port) or
        findStandaloneTarget(contact.type_description, contact.guid, categories)
    if target then
      table.insert(targetlist, target)
    end
  end

  Logger.log(constants.TAGS.TARGETING_PROCESS, LogFormat.line("OK", {
    side = sideName,
    action = "scan_targets",
    contacts = #contacts,
    targets = #targetlist
  }))
end

-- ============================================================================
-- Contact Filtering
-- ============================================================================

---@param contact CMO__Contact
---@param maxAge number Seconds
---@return boolean # True if the latest detection is within maxAge
local function isFresh(contact, maxAge)
  local detections = contact.lastDetections
  return detections ~= nil and detections[1].age <= maxAge
end

---@param params SBJ__FilterParams
---@param predicate fun(contact: CMO__Contact): boolean
---@return string[] # Matching contact GUIDs
local function filterContactsInAreas(params, predicate)
  local results = {}
  for _, area in ipairs(params.areas) do
    for _, contact in ipairs(params.contacts) do
      if predicate(contact) and isFresh(contact, params.contactAge) and contact:inArea(area) then
        table.insert(results, contact.guid)
      end
    end
  end

  return results
end

---@param contact CMO__Contact
---@return boolean # True if the contact is a mobile ground facility
local function isMobileFacility(contact)
  return contact.typed == constants.CONTACT_TYPES.FACILITY_MOBILE
end

---@param params SBJ__FilterParams
---@return string[] # Matching mobile facility contact GUIDs
local function findGroundTargets(params)
  return filterContactsInAreas(params, isMobileFacility)
end

---@param contacts CMO__Contact[]
local function setMobileFacilitiesHostile(contacts)
  for _, contact in ipairs(contacts) do
    if isMobileFacility(contact) then
      contact.posture = "H"
    end
  end
end

---@param params SBJ__FilterParams
---@return string[] # Matching AEW contact GUIDs
local function findAirborne(params)
  return filterContactsInAreas(params, function(contact)
    if not contact.emissions or not contact.emissions[1] then
      return false
    end

    return AEW_SENSOR_DBIDS[contact.emissions[1].sensor_dbid] ~= nil
        and contact.typed == constants.CONTACT_TYPES.AIR
  end)
end

---@param params SBJ__FilterParams
---@return string[] # Matching emitting SAM contact GUIDs
local function evaluateEmissions(params)
  return filterContactsInAreas(params, function(contact)
    if not contact.emissions or not contact.emissions[1] then
      return false
    end

    return SAM_SENSOR_DBIDS[contact.emissions[1].sensor_dbid] ~= nil
  end)
end

---@param params SBJ__FilterParams
---@return string[] # Matching C2 contact GUIDs
local function findC2(params)
  return filterContactsInAreas(params, function(contact)
    for _, pattern in ipairs(C2_PATTERNS) do
      if string.find(contact.type_description, pattern) then
        return true
      end
    end

    return false
  end)
end

---@param params SBJ__FilterParams
---@return string[] # Matching surface contact GUIDs
local function findNavalTargets(params)
  return filterContactsInAreas(params, function(contact)
    return contact.typed == constants.CONTACT_TYPES.SURFACE
  end)
end

---@param config SBJ__Config
---@param distance number Nautical miles
---@param transmission SBJ__RadioTransmissionState
---@return boolean # True if within maxRangeNm and above detection threshold
local function isWithinRange(config, distance, transmission)
  return distance <= config.red.sigint.maxRangeNm and transmission.currentDetectionLevel > config.red.sigint.maxCount
end

---@param config SBJ__Config
---@param transmissionMap table<string, SBJ__RadioTransmissionState>
---@param contacts string[]
---@return string[] # Contact GUIDs near radio sources
local function filterTargetsWithinRangeOfRadioSource(config, transmissionMap, contacts)
  local targets = {}

  for _, guid in ipairs(contacts) do
    local contact = GameApi.ScenEdit_GetContact(constants.SIDES.RED, guid)
    if contact then
      for _, tm in pairs(transmissionMap) do
        local distance = GameApi.Tool_Range({ latitude = tm.latitude, longitude = tm.longitude }, guid)
        if distance and isWithinRange(config, distance, tm) then
          table.insert(targets, guid)
        end
      end
    end
  end

  return targets
end

---@param params SBJ__FilterParams
---@return string[] # Contact GUIDs near radio sources
local function findRadioDirection(params)
  local candidates = findGroundTargets(params)
  Utils.addAll(candidates, findC2(params))

  return filterTargetsWithinRangeOfRadioSource(params.config, params.transmissions, candidates)
end

-- ============================================================================
-- Battle Damage Assessment
-- ============================================================================

---@param target CMO__Contact
---@param contactAge number Seconds
---@param opts? SBJ__ProcessTargetsOpts
---@return boolean # True if target is valid for strike
local function evaluateTarget(target, contactAge, opts)
  local actualUnit = GameApi.ScenEdit_GetUnit(target.actualunitid)
  if not actualUnit then
    return false
  end

  if opts and opts.isFirstWave then
    return true
  end

  local isHelipad = string.find(target.type_description, "Helipad") ~= nil
  if isHelipad then
    return #actualUnit.embarkedUnits.Aircraft > 0
  end

  local bda = target.BDA
  if not bda or bda.STRUCTURAL == BDA_STATUS.HEAVY_DAMAGE then
    return false
  end

  return isFresh(target, contactAge)
end

---@param guids string[]
---@param contactAge number Seconds
---@param opts? SBJ__ProcessTargetsOpts
---@return string[] # Contact GUIDs that passed BDA
local function evaluateTargetsDamage(guids, contactAge, opts)
  local evaluatedTargetlist = {}

  for _, guid in ipairs(guids) do
    local actualTarget = GameApi.ScenEdit_GetContact(constants.SIDES.RED, guid)
    if actualTarget and evaluateTarget(actualTarget, contactAge, opts) then
      table.insert(evaluatedTargetlist, actualTarget.guid)
    end
  end

  return evaluatedTargetlist
end

-- ============================================================================
-- Target Query
-- ============================================================================

---@param targetlist SBJ__TargetEntry[]
---@param queryParams SBJ__TargetQueryEntry[]
---@return string[] # Matching target GUIDs
function TargetingProcess.filterTargetsByTypeAndBase(targetlist, queryParams)
  local selectedTargetlist = {}

  for _, item in ipairs(targetlist) do
    for _, param in ipairs(queryParams) do
      local isNameMatched = not param.baseName or string.find(item.name, param.baseName) ~= nil
      local isSubTypeMatched = false

      for _, subType in ipairs(param.subTypes) do
        if string.find(item.subType, subType) ~= nil then
          isSubTypeMatched = true
          break
        end
      end

      if isNameMatched and isSubTypeMatched then
        table.insert(selectedTargetlist, item.guid)
      end
    end
  end

  return selectedTargetlist
end

-- ============================================================================
-- Dynamic Target Processing
-- ============================================================================

---@type table<string, fun(params: SBJ__FilterParams): string[]|nil>
local FILTERS = {
  findInfantry = findGroundTargets,
  findAirborne = findAirborne,
  evaluateEmissions = evaluateEmissions,
  findNavalTargets = findNavalTargets,
  findC2 = findC2,
  findRadioDirection = findRadioDirection,
}

---@type table<string, true>
local HOSTILE_MOBILE_FACILITY_FILTERS = {
  findInfantry = true,
  findRadioDirection = true,
}

---@param params SBJ__FilterParams
---@param filterName string
---@param targetGUIDs string[]
---@return SBJ__TrackingRequestEntry|nil # nil when the filter needs no tracking
local function buildTrackingRequest(params, filterName, targetGUIDs)
  local trackingConfig = RECON_TRACKING_CONFIG[filterName]
  if not trackingConfig then
    return nil
  end

  local target = trackingConfig.getTarget(params, targetGUIDs)
  if not target then
    return nil
  end

  return { platformDBID = trackingConfig.platformDBID, target = target }
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
---@param targetConfig SBJ__TargetTemplate
---@return SBJ__FilterParams
local function buildFilterParams(config, plannerState, contacts, targetConfig)
  return {
    contacts = contacts,
    areas = targetConfig.areas,
    contactAge = targetConfig.contactAge,
    config = config,
    transmissions = plannerState.transmissions,
  }
end

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
---@param targetConfig SBJ__TargetTemplate
---@return string[] strikeTargets
---@return SBJ__TrackingRequestEntry[] trackingRequests
local function processDynamicTargets(config, plannerState, contacts, targetConfig)
  local filterNames = targetConfig.filterNames
  if not filterNames or #filterNames == 0 then
    return {}, {}
  end

  local strikeTargets = {}
  local trackingRequests = {}
  local filterParams = buildFilterParams(config, plannerState, contacts, targetConfig)

  for _, filterName in ipairs(filterNames) do
    local targetingFunction = FILTERS[filterName]
    if targetingFunction then
      if HOSTILE_MOBILE_FACILITY_FILTERS[filterName] then
        setMobileFacilitiesHostile(contacts)
      end

      local targets = targetingFunction(filterParams)
      if targets and #targets > 0 then
        local request = buildTrackingRequest(filterParams, filterName, targets)
        if request then
          table.insert(trackingRequests, request)
        end

        Utils.addAll(strikeTargets, targets)
      end
    else
      Logger.warn(LogFormat.line("WARN", { filter = filterName, reason = "unknown_target_filter" }))
    end
  end

  return strikeTargets, trackingRequests
end

---@param plannerState SBJ__StrikePlannerState
---@param targetConfig SBJ__TargetTemplate
---@param opts? SBJ__ProcessTargetsOpts
---@return string[] # Fixed target GUIDs that passed BDA
local function processFixedTargets(plannerState, targetConfig, opts)
  if not targetConfig.objs then
    return {}
  end

  local candidates = TargetingProcess.filterTargetsByTypeAndBase(plannerState.targetlist, targetConfig.objs)

  return evaluateTargetsDamage(candidates, targetConfig.contactAge, opts)
end

-- ============================================================================
-- Public API
-- ============================================================================

---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param params SBJ__ProcessTargetsParams
---@param opts? SBJ__ProcessTargetsOpts
---@return string[] targets
---@return SBJ__TrackingRequestEntry[] trackingRequests
function TargetingProcess.processTargets(config, plannerState, params, opts)
  local targetConfig = params.targetConfig
  if type(targetConfig.filterNames) == "table" and #targetConfig.filterNames > 0 then
    return processDynamicTargets(config, plannerState, params.contacts, targetConfig)
  end

  return processFixedTargets(plannerState, targetConfig, opts), {}
end

return TargetingProcess
