local constants = require("src.core.constants")
local GameApi = require("src.utils.gameApi")
local GameUtils = require("src.utils.gameUtils")
local LogFormat = require("src.utils.logFormat")
local Logger = require("src.utils.logger")

local GnssJamming = {}

---@type table<string, SBJ__GNSSJammingResult>
local RESULT = {
  JAMMED     = { name = "jammed", tag = "OK" },
  RESISTED   = { name = "resisted", tag = "SKIP" },
  NOT_GUIDED = { name = "not_guided", tag = "SKIP" },
  NO_COURSE  = { name = "no_course", tag = "FAIL", isError = true, reason = "no_course_data" },
  NO_WEAPON  = { name = "no_weapon", tag = "ERROR", isError = true, reason = "no_weapon_unit_found" },
}

---@return CMO__Unit|nil
local function resolveWeapon()
  local weapon = GameApi.ScenEdit_UnitX()
  return weapon and GameApi.ScenEdit_GetUnit(weapon.guid)
end

---@param gnssGuidedWeapons SBJ__GNSSJammedWeapon[]
---@param dbid number
---@return SBJ__GNSSJammedWeapon|nil
local function findGnssGuidedWeapon(gnssGuidedWeapons, dbid)
  for _, wpn in ipairs(gnssGuidedWeapons) do
    if dbid == wpn.dbid then
      return wpn
    end
  end

  return nil
end

---@param jammingResistance number
---@return boolean
local function rollJammingResistance(jammingResistance)
  return math.random(100) > jammingResistance
end

---@param originalLat number|string
---@param originalLon number|string
---@return number lat
---@return number lon
local function calculateDeviation(originalLat, originalLon)
  local lat = originalLat + math.random(-100, 100) / 10 ^ 4
  local lon = originalLon + math.random(-100, 100) / 10 ^ 4

  return lat, lon
end

---@param weaponUnit CMO__Unit
---@param lat number
---@param lon number
local function buildDeviatedCourse(weaponUnit, lat, lon)
  local course = {}
  for k, v in ipairs(weaponUnit.course) do
    course[k] = v
  end

  course[math.max(#course, 1)] = { latitude = lat, longitude = lon, TypeOf = "TerminalPoint" }

  weaponUnit.course = course
  weaponUnit.target = { latitude = lat, longitude = lon, guid = "BOL" }
end

---@param gnssGuidedWeapons SBJ__GNSSJammedWeapon[]
---@return SBJ__GNSSJammingResult result
---@return string|nil weaponName
local function rollJamming(gnssGuidedWeapons)
  local weaponUnit = resolveWeapon()
  if not weaponUnit then
    return RESULT.NO_WEAPON, nil
  end

  local weaponConfig = findGnssGuidedWeapon(gnssGuidedWeapons, weaponUnit.dbid)
  if not weaponConfig then
    return RESULT.NOT_GUIDED, weaponUnit.name
  end

  if not rollJammingResistance(weaponConfig.jammingResistance) then
    return RESULT.RESISTED, weaponUnit.name
  end

  if not weaponUnit.course then
    return RESULT.NO_COURSE, weaponUnit.name
  end

  local aimPoint = weaponUnit.course[#weaponUnit.course] or weaponUnit.target
  local lat, lon = calculateDeviation(aimPoint.latitude, aimPoint.longitude)
  buildDeviatedCourse(weaponUnit, lat, lon)

  return RESULT.JAMMED, weaponUnit.name
end

---@param unit CMO__Unit
---@param descriptor SBJ__GNSSJammerDescriptor
---@param point CMO__Location
---@param sideName string
---@return boolean
local function createJammingZone(unit, descriptor, point, sideName)
  local enemySideName = GameUtils.getCachedSideConfig(sideName).enemySide

  local area = GameUtils.createArea(point, {
    side = sideName,
    shape = "circle",
    distance = descriptor.radiusNm
  })
  if type(area) ~= "table" then
    return false
  end

  GameApi.ScenEdit_SetEMCON("Unit", unit.guid, "OECM=Active")

  GameApi.ScenEdit_AddZone(sideName, constants.ZONE_TYPES.STANDARD, {
    description = descriptor.zoneName,
    area = area
  })

  GameUtils.setUnitEntersAreaEvent({
    name = descriptor.zoneName,
    mode = "add",
    filter = { TargetSide = enemySideName, TargetType = constants.TARGET_TYPES.WEAPON },
    area = area,
    script = "GnssJamming.processJamming(config, \"" .. sideName .. "\")"
  }, { isRepeatable = true })

  return true
end

---Find a side's jamming zone by its description, with its area loaded
---@param sideObj CMO__Side
---@param zoneName string
---@return CMO__Zone|nil
local function findZone(sideObj, zoneName)
  for _, zone in ipairs(sideObj.standardzones) do
    if zone.description == zoneName then
      return sideObj:getstandardzone(zone.guid)
    end
  end

  return nil
end

---@param zone CMO__Zone
---@param sideName string
local function removeZoneResources(zone, sideName)
  for _, rp in ipairs(zone.area) do
    GameApi.ScenEdit_DeleteReferencePoint({ side = sideName, name = rp.name })
  end

  GameApi.ScenEdit_RemoveZone(sideName, constants.ZONE_TYPES.STANDARD, { Description = zone.description })
  GameUtils.setUnitEntersAreaEvent({ name = zone.description, mode = "remove" })
end

---@param sideName string
---@param descriptors SBJ__GNSSJammerDescriptor[]|table<string, SBJ__GNSSJammerDescriptor>
local function removeJammers(sideName, descriptors)
  local sideObj = GameApi.VP_GetSide({ name = sideName })
  if not sideObj then
    return
  end

  local report = LogFormat.report(constants.TAGS.GNSS_JAMMING, "side=" .. sideName, "Remove GNSS jammers")

  for _, descriptor in pairs(descriptors) do
    local zone = findZone(sideObj, descriptor.zoneName)
    if zone then
      removeZoneResources(zone, sideName)
      GameApi.ScenEdit_DeleteUnit({ side = sideName, unitname = descriptor.name })
      report.add("OK", { jammer = descriptor.name, zone = descriptor.zoneName })
    end
  end

  report.emit()
end

---@param sideName string
---@param descriptors SBJ__GNSSJammerDescriptor[]|table<string, SBJ__GNSSJammerDescriptor>
---@param scatter boolean
---@return number
local function addJammers(sideName, descriptors, scatter)
  local successCount = 0
  local report = LogFormat.report(constants.TAGS.GNSS_JAMMING, "side=" .. sideName, "Add GNSS jammers")

  for _, descriptor in pairs(descriptors) do
    local unit, point = GameUtils.tryAddUnit({
      side = sideName,
      name = descriptor.name,
      pos = descriptor.pos,
      randomRadiusNm = scatter and descriptor.randomRadiusNm or 0,
      unitDBID = constants.PLATFORMS.GPS_JAMMER
    })
    if not unit or not point then
      report.add("FAIL", {
        jammer = descriptor.name,
        zone = descriptor.zoneName,
        reason = "unit_creation_failed"
      })
    elseif createJammingZone(unit, descriptor, point, sideName) then
      successCount = successCount + 1

      report.add("OK", { jammer = descriptor.name, zone = descriptor.zoneName })
    else
      report.add("FAIL", {
        jammer = descriptor.name,
        zone = descriptor.zoneName,
        reason = "zone_creation_failed"
      })
    end
  end

  report.emit({ created = successCount })

  return successCount
end

---Process GNSS jamming for weapons entering jamming zone
---Called from 'Unit Enters Area' event trigger
---@param config SBJ__Config
---@param sideName string
---@return boolean # Whether jamming was successfully applied
function GnssJamming.processJamming(config, sideName)
  local side = GameUtils.getCachedSideConfig(sideName).field
  local result, weaponName = rollJamming(config[side].gnssJamming.gnssGuidedWeapons)
  local fields = { result = result.name, weapon = weaponName, reason = result.reason }

  if result.isError then
    Logger.error(LogFormat.line(result.tag, LogFormat.merge({ module = constants.TAGS.GNSS_JAMMING }, fields)))
    return false
  end

  Logger.log(constants.TAGS.GNSS_JAMMING, LogFormat.line(result.tag, LogFormat.merge({ side = sideName }, fields)))

  return result == RESULT.JAMMED
end

---Replace a side's GNSS jammers: remove each descriptor's old jammer and zone, then add a new one
---@param sideName string
---@param descriptors SBJ__GNSSJammerDescriptor[]|table<string, SBJ__GNSSJammerDescriptor>
---@param scatter boolean Place each jammer at a random point within its randomRadiusNm instead of exactly at pos
---@return number # Number of jammers successfully created
function GnssJamming.replaceJammers(sideName, descriptors, scatter)
  removeJammers(sideName, descriptors)
  return addJammers(sideName, descriptors, scatter)
end

---Replace a side's GNSS jammers with fresh ones scattered around the positions in its config
---@param config SBJ__Config
---@param sideName string
---@return number # Number of jammers successfully created
function GnssJamming.deploySide(config, sideName)
  local descriptors = config[GameUtils.getCachedSideConfig(sideName).field].gnssJamming.jammers
  return GnssJamming.replaceJammers(sideName, descriptors, true)
end

---Remove the jamming zone of a destroyed GNSS jammer
---Does NOT delete the jammer unit, only the zone and event
---@param config SBJ__Config
---@param unit CMO__Unit
---@return boolean # Whether the zone was successfully removed
function GnssJamming.processJammerDestruction(config, unit)
  local sideName = unit.side

  local sideObj = GameApi.VP_GetSide({ name = sideName })
  if not sideObj then
    return false
  end

  local descriptor = config[GameUtils.getCachedSideConfig(sideName).field].gnssJamming.jammers[unit.name]
  if not descriptor then
    return false
  end

  local zone = findZone(sideObj, descriptor.zoneName)
  if not zone then
    return false
  end

  removeZoneResources(zone, sideName)
  Logger.log(constants.TAGS.GNSS_JAMMING, LogFormat.line("OK", {
    zone = descriptor.zoneName,
    side = sideName,
    jammer = descriptor.name,
    result = "removed"
  }))

  return true
end

return GnssJamming
