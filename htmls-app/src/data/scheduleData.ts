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
        { type: 'air', name: 'AIR/SEAD/SAM/W/1', isExecuted: true },
        { type: 'ground', name: 'FSEM/SAM/1', isExecuted: true },
      ],
    },
    {
      type: 'UAV',
      reconTime: NOW - 2 * HOUR,
      triggerTime: NOW - 2 * HOUR + 600,
      windowEndTime: NOW - 2 * HOUR + 600 + WINDOW,
      isExecuted: false,
      operations: [
        { type: 'air', name: 'AIR/STRIKE/AB/W/1', isExecuted: true },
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
};
