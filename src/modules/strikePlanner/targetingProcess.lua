local GameApi = require("src.utils.gameApi")
local Utils = require("src.utils.utils")
local Logger = require("src.utils.logger")
local LogFormat = require("src.utils.logFormat")
local constants = require("src.core.constants")

local TargetingProcess = {}

-- ============================================================================
-- Enumerations & Lookup Tables
-- ============================================================================

---Target category labels for targetlist entries
local TARGET_CATEGORY = {
  AIRFIELD = "Airfield",
  PORT = "Port",
  ISR = "ISR",
  SAM = "SAM",
  ASM = "ASM",
  C2 = "C2",
}

---SAM radar sensor DBID lookup (TK-3, TK-2, PAC-3, TC-2)
local SAM_SENSOR_DBIDS = {
  [constants.SENSORS.TK3_LONG_MOUNTAIN] = true,
  [constants.SENSORS.TK3_LONG_WHITE_2] = true,
  [constants.SENSORS.TK2_CS_MPG25] = true,
  [constants.SENSORS.PAC3_MPQ65] = true,
  [constants.SENSORS.TC2_CS_MPQ90] = true,
  [constants.SENSORS.TPS_43F] = true,
}

---Airborne early warning sensor DBID lookup (P-3C SEAVUE, E-2K APS-145)
local AEW_SENSOR_DBIDS = {
  [constants.SENSORS.P3C_SEAVUE] = true,
  [constants.SENSORS.E2K_APS145] = true,
}

---C2 facility name patterns
local C2_PATTERNS = { "ROCC", "TAAOC" }

---Battle Damage Assessment structural status
local BDA_STATUS = {
  HEAVY_DAMAGE = "Heavy damage",
}

local AIRFIELD_PATTERN_KEYS = {
  "runwayPattern", "taxiwayPattern", "shelterPattern", "hangarPattern",
  "tarmacPattern", "helipadPattern", "ammoBunkerPattern", "ammoRevetmentPattern",
}

---Standalone target matching rules: { patternKey, subKey, category }
local STANDALONE_TARGET_RULES = {
  { patternKey = "radar", subKey = "radarPattern",    category = TARGET_CATEGORY.ISR },
  { patternKey = "sam",   subKey = "skyBowPattern",   category = TARGET_CATEGORY.SAM },
  { patternKey = "asm",   subKey = "asmPattern",      category = TARGET_CATEGORY.ASM },
  { patternKey = "c2",    subKey = "hengshanPattern", category = TARGET_CATEGORY.C2 },
}

---Reconnaissance tracking configuration per filter
---Maps filter names to their reconnaissance platform and target resolution logic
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

---Check if location is within threshold distance from contact
---@param location CMO__Location|nil
---@param guid string
---@param threshold number Distance threshold in nautical miles
---@return boolean # True if within threshold, false otherwise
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

---Empty an array in place so holders of the same table see the change
---@param list any[]
local function removeAll(list)
  for i = #list, 1, -1 do
    list[i] = nil
  end
end

---Check if description matches any of the patterns named by keys
---@param description string
---@param patterns table<string, string>
---@param keys string[]
---@return boolean
local function matchesAnyPattern(description, patterns, keys)
  for _, key in ipairs(keys) do
    if string.find(description, patterns[key]) then
      return true
    end
  end
  return false
end

---Initialize location map for bases or ports from contacts
---@param contacts CMO__Contact[]
---@param locationNames string[]
---@return table<string, CMO__Location> # Map of location names to coordinates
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

---Match contact against airfield-related patterns
---@param contact CMO__Contact
---@param baseLocationMap table<string, CMO__Location>
---@param threshold number Distance threshold in nautical miles
---@param patterns SBJ__AirfieldPatternConfig
---@return SBJ__TargetEntry|nil # Target entry or nil if no match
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

---Match contact against port-related patterns
---@param contact CMO__Contact
---@param portLocationMap table<string, CMO__Location>
---@param threshold number Distance threshold in nautical miles
---@param patterns SBJ__PortPatternConfig
---@return SBJ__TargetEntry|nil # Target entry or nil if no match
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

---Match contact against standalone target patterns (Radar, SAM, ASM, C2)
---@param description string
---@param guid string
---@param patterns SBJ__TargetCategoryPatternConfig
---@return SBJ__TargetEntry|nil # Target entry or nil if no match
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

---Scan and categorize contacts into a target list
---Results replace the contents of targetlist in place so the persisted table stays the same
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

---Check if a contact was detected recently enough to strike
---@param contact CMO__Contact
---@param maxAge number Maximum acceptable contact age in seconds
---@return boolean
local function isFresh(contact, maxAge)
  local detections = contact.lastDetections
  return detections ~= nil and detections[1].age <= maxAge
end

---Filter fresh contacts matching predicate within the target areas
---@param params SBJ__FilterParams
---@param predicate fun(contact: CMO__Contact): boolean
---@return string[] # GUIDs of matching contacts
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
---@return boolean
local function isMobileFacility(contact)
  return contact.typed == constants.CONTACT_TYPES.FACILITY_MOBILE
end

---Find ground targets (infantry or mobile vehicles) within specified areas
---@param params SBJ__FilterParams
---@return string[] # Array of ground unit GUIDs found in target areas
local function findGroundTargets(params)
  return filterContactsInAreas(params, isMobileFacility)
end

---Set every mobile facility contact hostile, in or out of the target areas
---@param contacts CMO__Contact[]
local function setMobileFacilitiesHostile(contacts)
  for _, contact in ipairs(contacts) do
    if isMobileFacility(contact) then
      contact.posture = "H"
    end
  end
end

---Find airborne early warning aircraft (P-3C, E-2K) within specified areas
---@param params SBJ__FilterParams
---@return string[] # Array of airborne early warning aircraft GUIDs
local function findAirborne(params)
  return filterContactsInAreas(params, function(contact)
    if not contact.emissions or not contact.emissions[1] then
      return false
    end
    return AEW_SENSOR_DBIDS[contact.emissions[1].sensor_dbid] ~= nil
        and contact.typed == constants.CONTACT_TYPES.AIR
  end)
end

---Analyze radar emissions to identify SAM systems
---@param params SBJ__FilterParams
---@return string[] # Array of SAM system GUIDs with active radar emissions
local function evaluateEmissions(params)
  return filterContactsInAreas(params, function(contact)
    if not contact.emissions or not contact.emissions[1] then
      return false
    end
    return SAM_SENSOR_DBIDS[contact.emissions[1].sensor_dbid] ~= nil
  end)
end

---Find Command and Control (C2) facilities
---@param params SBJ__FilterParams
---@return string[] # Array of C2 facility GUIDs (ROCC/TAAOC)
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

---Find naval targets (ships) within specified areas
---@param params SBJ__FilterParams
---@return string[] # Array of naval target GUIDs
local function findNavalTargets(params)
  return filterContactsInAreas(params, function(contact)
    return contact.typed == constants.CONTACT_TYPES.SURFACE
  end)
end

---Check if target is within range of a radio transmission source
---@param config SBJ__Config
---@param distance number Distance in nautical miles to radio source
---@param transmission SBJ__RadioTransmissionState
---@return boolean # true if target is within max range and transmission exceeds count threshold
local function isWithinRange(config, distance, transmission)
  return distance <= config.red.sigint.maxRangeNm and transmission.currentDetectionLevel > config.red.sigint.maxCount
end

---Filter targets that are within range of SIGINT-detected radio sources
---Cross-references contacts with SIGINT transmissions
---@param config SBJ__Config
---@param transmissionMap table<string, SBJ__RadioTransmissionState>
---@param contacts string[]
---@return string[] # Array of contact GUIDs near radio sources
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

---Find targets by radio direction (SIGINT-based targeting)
---Combines mobile targets and C2 units, filters by proximity to radio transmissions
---@param params SBJ__FilterParams
---@return string[] # Array of target GUIDs near radio sources
local function findRadioDirection(params)
  local candidates = findGroundTargets(params)
  Utils.addAll(candidates, findC2(params))
  return filterTargetsWithinRangeOfRadioSource(params.config, params.transmissions, candidates)
end

-- ============================================================================
-- Battle Damage Assessment
-- ============================================================================

---Evaluate if a target is valid for strike based on damage and detection status
---Checks BDA (Battle Damage Assessment), contact age, and special helipad conditions
---@param target CMO__Contact
---@param contactAge number Maximum acceptable contact age in seconds
---@param opts? SBJ__ProcessTargetsOpts isFirstWave accepts every live target and skips BDA filtering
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

---Assess target damage status (Battle Damage Assessment)
---Filters target list based on BDA, excluding heavily damaged targets (unless first wave)
---@param guids string[] Candidate target contact GUIDs
---@param contactAge number Maximum acceptable contact age in seconds
---@param opts? SBJ__ProcessTargetsOpts
---@return string[] # Array of target GUIDs that passed BDA evaluation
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

---Filter targets by type and base name
---@param targetlist SBJ__TargetEntry[]
---@param queryParams SBJ__TargetQueryEntry[]
---@return string[] # Array of target GUIDs matching query criteria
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

---Dynamic target filters keyed by the names used in targetConfig.filterNames
---@type table<string, fun(params: SBJ__FilterParams): string[]|nil>
local FILTERS = {
  findInfantry = findGroundTargets,
  findAirborne = findAirborne,
  evaluateEmissions = evaluateEmissions,
  findNavalTargets = findNavalTargets,
  findC2 = findC2,
  findRadioDirection = findRadioDirection,
}

---Filters whose run first sets every mobile facility contact hostile
---@type table<string, true>
local HOSTILE_MOBILE_FACILITY_FILTERS = {
  findInfantry = true,
  findRadioDirection = true,
}


---Build the recon tracking request a filter's results call for
---Only resolves the target; whether a UAV is actually sent is up to Recon.trackTargets.
---@param params SBJ__FilterParams
---@param filterName string
---@param targetGUIDs string[]
---@return SBJ__TrackingRequestEntry|nil # Request for the lead target, nil when the filter needs no tracking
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

---Build filter parameters for dynamic target filtering
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
---@param targetConfig SBJ__TargetTemplate
---@return SBJ__FilterParams # Filter parameters for filter functions
local function buildFilterParams(config, plannerState, contacts, targetConfig)
  return {
    contacts = contacts,
    areas = targetConfig.areas,
    contactAge = targetConfig.contactAge,
    config = config,
    transmissions = plannerState.transmissions,
  }
end

---Process dynamic targets using filter functions
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param contacts CMO__Contact[]
---@param targetConfig SBJ__TargetTemplate
---@return string[] strikeTargets Array of target GUIDs matching the filter criteria
---@return SBJ__TrackingRequestEntry[] trackingRequests Recon tracking the results call for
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

---Process fixed targets using BDA assessment
---@param plannerState SBJ__StrikePlannerState
---@param targetConfig SBJ__TargetTemplate
---@param opts? SBJ__ProcessTargetsOpts
---@return string[] # Array of target GUIDs that passed BDA assessment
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

---Process targets by routing to dynamic or fixed target processing
---Never touches the recon queue; the caller hands trackingRequests to Recon.trackTargets.
---@param config SBJ__Config
---@param plannerState SBJ__StrikePlannerState
---@param params SBJ__ProcessTargetsParams
---@param opts? SBJ__ProcessTargetsOpts
---@return string[] targets Array of target GUIDs
---@return SBJ__TrackingRequestEntry[] trackingRequests Recon tracking the targets call for; always empty for fixed targets
function TargetingProcess.processTargets(config, plannerState, params, opts)
  local targetConfig = params.targetConfig
  if type(targetConfig.filterNames) == "table" and #targetConfig.filterNames > 0 then
    return processDynamicTargets(config, plannerState, params.contacts, targetConfig)
  end

  return processFixedTargets(plannerState, targetConfig, opts), {}
end

return TargetingProcess
