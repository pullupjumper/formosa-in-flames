// Control Panel constants (tuning values and static geometry). Types live in
// `types/controlPanel.ts`; this file holds runtime values only.

export const CONFIG = {
  LOADOUT_COST: 100,
  INITIAL_SCORE: 1000,
  WEAPON_NAMES: {
    srbm: 'SRBM (ATACMS)',
    ascm: 'ASCM (Hsiung Feng III)',
    mlrs: 'MLRS (MK-45)',
    glcm: 'GLCM (Hsiung Feng IIE)',
    sam: 'SAM (Long-Range Air Defense)',
    mrbm: 'MRBM (DF-21D)',
  } as Record<string, string>,
};
