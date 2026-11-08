import type { ScheduleDebugData } from '@/types/generated';

// ============================================================================
// SCHEDULE DATA — recon queue and recon-triggered batches around a fixed "now"
// ============================================================================
const NOW = Date.UTC(2027, 5, 9, 9, 0, 0) / 1000;
const HOUR = 3600;
const WINDOW = 1800;

export const SCHEDULE_DATA: ScheduleDebugData = {
  currentTime: NOW,
  reconEntries: [
    {
      type: 'UAV',
      label: 'WZ7_RECON_NORTH',
      reconObjectiveId: 'NORTH_AIRBASES',
      startTime: NOW - 4 * HOUR,
      endTime: NOW - 2 * HOUR,
      hasLaunched: true,
      isFinished: true,
      hasScheduledOperations: true,
      unitGUID: 'uav-north-1',
    },
    {
      type: 'satellite',
      label: 'SAM_SITES',
      reconObjectiveId: 'SAM_SITES',
      endTime: NOW - 3 * HOUR,
      isFinished: true,
      hasScheduledOperations: true,
    },
    {
      type: 'UAV',
      label: 'WZ8_RECON_ISLAND',
      reconObjectiveId: 'ISLAND',
      startTime: NOW - HOUR,
      endTime: NOW + 1.5 * HOUR,
      hasLaunched: true,
      isFinished: false,
      hasScheduledOperations: false,
      unitGUID: 'uav-island-1',
    },
    {
      type: 'SIGINT',
      label: 'SIGINT',
      endTime: NOW + 3 * HOUR,
      isFinished: false,
      hasScheduledOperations: false,
    },
  ],
  operationBatches: [
    {
      type: 'satellite',
      reconTime: NOW - 3 * HOUR,
      triggerTime: NOW - 3 * HOUR,
      windowEndTime: NOW - 3 * HOUR + WINDOW,
      isExecuted: true,
      operations: [
        {
          type: 'air',
          name: 'AIR/SEAD/SAM/W/1',
          isExecuted: true,
          planName: 'AIR/SEAD/SAM/W/1/DYN-SAT-01',
        },
        {
          type: 'ground',
          name: 'FSEM/SAM/1',
          isExecuted: true,
          planName: 'FSEM/SAM/1/DYN-SAT-01',
        },
      ],
    },
    {
      type: 'UAV',
      reconTime: NOW - 2 * HOUR,
      triggerTime: NOW - 2 * HOUR + 600,
      windowEndTime: NOW - 2 * HOUR + 600 + WINDOW,
      isExecuted: false,
      operations: [
        {
          type: 'air',
          name: 'AIR/STRIKE/AB/W/1',
          isExecuted: true,
          planName: 'AIR/STRIKE/AB/W/1/DYN-UAV-01',
        },
        { type: 'ground', name: 'FSEM/AB/1', isExecuted: false },
      ],
    },
    {
      type: 'UAV',
      reconTime: NOW - 0.25 * HOUR,
      triggerTime: NOW - 0.25 * HOUR,
      windowEndTime: NOW - 0.25 * HOUR + WINDOW,
      isExecuted: false,
      operations: [{ type: 'air', name: 'AIR/STRIKE/AB/W/2', isExecuted: false }],
    },
  ],
  airWaves: [
    {
      name: 'AIR/OPENING/W/1',
      isGenerated: false,
      isActivated: true,
      hasLaunched: true,
      packages: [
        {
          label: 'OPENING STRIKE 1',
          hasLaunched: true,
          readyTime: NOW - 4.6 * HOUR,
          roles: [
            { role: 'tanker', missionName: 'OPENING TANKER 1', startTime: NOW - 4.5 * HOUR },
            { role: 'striker', missionName: 'OPENING STRIKE 1', startTime: NOW - 4.25 * HOUR },
            { role: 'escort', missionName: 'OPENING ESCORT 1', startTime: NOW - 4.25 * HOUR },
          ],
        },
      ],
    },
    {
      name: 'AIR/SEAD/SAM/W/1/DYN-SAT-01',
      isGenerated: true,
      isActivated: true,
      hasLaunched: true,
      packages: [
        {
          label: 'SEAD 1',
          hasLaunched: true,
          readyTime: NOW - 2.6 * HOUR,
          roles: [
            { role: 'striker', missionName: 'SEAD 1', startTime: NOW - 2.5 * HOUR },
            { role: 'jammer', missionName: 'SEAD JAMMER 1', startTime: NOW - 2.5 * HOUR },
          ],
        },
      ],
    },
    {
      name: 'AIR/STRIKE/AB/W/1/DYN-UAV-01',
      isGenerated: true,
      isActivated: true,
      hasLaunched: false,
      packages: [
        {
          label: 'AB STRIKE 1',
          hasLaunched: true,
          readyTime: NOW - 0.5 * HOUR,
          roles: [{ role: 'striker', missionName: 'AB STRIKE 1', startTime: NOW - 0.25 * HOUR }],
        },
        {
          label: 'AB STRIKE 2',
          hasLaunched: false,
          roles: [
            { role: 'striker', missionName: 'AB STRIKE 2', startTime: NOW + 0.75 * HOUR },
            { role: 'escort', missionName: 'AB ESCORT 2', startTime: NOW + 0.75 * HOUR },
          ],
        },
      ],
    },
  ],
  fireSupportMatrices: [
    {
      name: 'FSEM/SAM/1/DYN-SAT-01',
      isGenerated: true,
      isActivated: true,
      allLaunchersInPosition: true,
      isFinished: true,
      tasks: [
        {
          name: 'SAM-1',
          missileSystemType: 'PHL16',
          startTime: NOW - 2.25 * HOUR,
          isFinished: true,
        },
        { name: 'SAM-2', missileSystemType: 'PHL16', startTime: NOW - 2 * HOUR, isFinished: true },
      ],
    },
    {
      name: 'FSEM/C2/1',
      isGenerated: false,
      isActivated: true,
      allLaunchersInPosition: false,
      isFinished: false,
      tasks: [
        { name: 'C2-1', missileSystemType: 'DF15', startTime: NOW + 0.5 * HOUR, isFinished: false },
        { name: 'C2-2', missileSystemType: 'DF15', startTime: NOW + 2 * HOUR, isFinished: false },
      ],
    },
  ],
};
