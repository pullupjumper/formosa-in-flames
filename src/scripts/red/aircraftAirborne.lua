local PersistentState = require("src.core.persistentState")
local StrikePlanner = require("src.modules.strikePlanner.init")
local GameApi = require("src.utils.gameApi")
local config = require("src.core.config")
local unit = GameApi.ScenEdit_UnitX()

if not unit then
  return
end

PersistentState.read(function(saveData)
  StrikePlanner.skipReconTransit(config, PersistentState.recon(saveData), unit)
end)
