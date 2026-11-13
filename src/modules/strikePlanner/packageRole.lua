local PackageRole = {}

-- Tanker first: receiver missions name their tankers in opts.TankerMissionList.
---@type SBJ__RoleKey[]
PackageRole.ALL = { "tanker", "striker", "escort", "wildWeasel", "jammer" }

---@type SBJ__RoleKey[]
PackageRole.RECEIVERS = { "striker", "escort", "wildWeasel", "jammer" }

---@type SBJ__RoleKey[]
PackageRole.SUPPORT = { "escort", "wildWeasel", "jammer" }

---Mission parameters one role creates: a tanker flies several missions, every other role one
---@param role SBJ__RoleKey
---@param roleData SBJ__MissionDeploymentDescriptor|SBJ__TankerMissionDeploymentDescriptor
---@return SBJ__MissionCreationParams[]
function PackageRole.missions(role, roleData)
  if role == "tanker" then
    return roleData.missionCreationParams or {}
  end

  return { roleData.missionCreationParams }
end

return PackageRole
