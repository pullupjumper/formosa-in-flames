import type {
  ScheduleDebugData,
  ScheduleMatrix,
  ScheduleOperationBatch,
  ScheduleWave,
} from '@/types/generated';
import { describe, expect, it } from 'vitest';
import {
  buildPlanSources,
  buildTimeTicks,
  calculatePercent,
  calculateTimeRange,
  formatDuration,
  resolveBatchState,
  resolveMatrixState,
  resolveReconState,
  resolveWaveState,
} from './scheduleTimeline';

const NOW = Date.UTC(2027, 5, 9, 9, 0, 0) / 1000;
const HOUR = 3600;

const EMPTY: ScheduleDebugData = {
  currentTime: NOW,
  reconEntries: [],
  operationBatches: [],
  airWaves: [],
  fireSupportMatrices: [],
};

const batch = (overrides: Partial<ScheduleOperationBatch> = {}): ScheduleOperationBatch => ({
  type: 'UAV',
  reconTime: NOW,
  triggerTime: NOW + 600,
  windowEndTime: NOW + 600 + 1800,
  isExecuted: false,
  operations: [],
  ...overrides,
});

describe('calculateTimeRange', () => {
  it('centres an empty schedule on now', () => {
    expect(calculateTimeRange(EMPTY)).toEqual({ start: NOW - HOUR, end: NOW + HOUR });
  });

  it('covers takeoff, window end and now', () => {
    const range = calculateTimeRange({
      ...EMPTY,
      reconEntries: [
        {
          type: 'UAV',
          label: 'A',
          startTime: NOW - 2 * HOUR,
          endTime: NOW - HOUR,
          isFinished: true,
          hasScheduledOperations: true,
        },
      ],
      operationBatches: [batch({ windowEndTime: NOW + 3 * HOUR })],
    });

    expect(range.start).toBeLessThan(NOW - 2 * HOUR);
    expect(range.end).toBeGreaterThan(NOW + 3 * HOUR);
    expect(calculatePercent(NOW, range)).toBeGreaterThan(0);
    expect(calculatePercent(NOW, range)).toBeLessThan(100);
  });
});

describe('buildTimeTicks', () => {
  it('puts ticks on round hours inside the range', () => {
    const ticks = buildTimeTicks({ start: NOW - 10 * 60, end: NOW + 4 * HOUR }, 8);

    expect(ticks.map((tick) => tick.label)).toEqual(['09:00', '10:00', '11:00', '12:00', '13:00']);
  });

  it('dates the midnight tick', () => {
    const midnight = Date.UTC(2027, 5, 10) / 1000;
    const ticks = buildTimeTicks({ start: midnight - HOUR, end: midnight + HOUR }, 4);

    expect(ticks.find((tick) => tick.time === midnight)?.label).toBe('06/10 00:00');
  });
});

describe('resolveBatchState', () => {
  it('follows the observation window', () => {
    expect(resolveBatchState(batch(), NOW)).toBe('waiting');
    expect(resolveBatchState(batch(), NOW + 900)).toBe('in-window');
    expect(resolveBatchState(batch(), NOW + 3 * HOUR)).toBe('expired');
  });

  it('reports a finished batch as executed whatever the time', () => {
    expect(resolveBatchState(batch({ isExecuted: true }), NOW + 3 * HOUR)).toBe('executed');
  });
});

describe('resolveReconState', () => {
  const entry = {
    type: 'UAV' as const,
    label: 'A',
    startTime: NOW,
    endTime: NOW + HOUR,
    isFinished: false,
    hasScheduledOperations: false,
  };

  it('is scheduled before takeoff, then active until it finishes', () => {
    expect(resolveReconState(entry, NOW - 1)).toBe('scheduled');
    expect(resolveReconState(entry, NOW + 1)).toBe('active');
    expect(resolveReconState({ ...entry, isFinished: true }, NOW + 1)).toBe('finished');
  });
});

describe('formatDuration', () => {
  it('formats seconds, minutes and hours', () => {
    expect(formatDuration(30)).toBe('30s');
    expect(formatDuration(600)).toBe('10m');
    expect(formatDuration(HOUR + 5 * 60)).toBe('1h05m');
  });
});

const wave = (overrides: Partial<ScheduleWave> = {}): ScheduleWave => ({
  name: 'W/1',
  isGenerated: false,
  isActivated: true,
  hasLaunched: false,
  packages: [],
  ...overrides,
});

const matrix = (overrides: Partial<ScheduleMatrix> = {}): ScheduleMatrix => ({
  name: 'M/1',
  isGenerated: false,
  isActivated: true,
  allLaunchersInPosition: false,
  isFinished: false,
  tasks: [],
  ...overrides,
});

describe('calculateTimeRange with plans', () => {
  it('stretches to the latest role takeoff and task fire time', () => {
    const range = calculateTimeRange({
      ...EMPTY,
      airWaves: [
        wave({
          packages: [
            {
              label: 'P',
              hasLaunched: false,
              roles: [{ role: 'striker', startTime: NOW + 5 * HOUR }],
            },
          ],
        }),
      ],
      fireSupportMatrices: [
        matrix({
          tasks: [
            { name: 'T', missileSystemType: 'X', startTime: NOW - 6 * HOUR, isFinished: false },
          ],
        }),
      ],
    });

    expect(range.start).toBeLessThan(NOW - 6 * HOUR);
    expect(range.end).toBeGreaterThan(NOW + 5 * HOUR);
  });
});

describe('plan states', () => {
  it('reads a wave as inactive, activated, then launched', () => {
    expect(resolveWaveState(wave({ isActivated: false }))).toBe('inactive');
    expect(resolveWaveState(wave())).toBe('activated');
    expect(resolveWaveState(wave({ hasLaunched: true }))).toBe('launched');
  });

  it('reads a matrix as inactive, activated, in position, then finished', () => {
    expect(resolveMatrixState(matrix({ isActivated: false }))).toBe('inactive');
    expect(resolveMatrixState(matrix())).toBe('activated');
    expect(resolveMatrixState(matrix({ allLaunchersInPosition: true }))).toBe('in-position');
    expect(resolveMatrixState(matrix({ isFinished: true }))).toBe('finished');
  });
});

describe('buildPlanSources', () => {
  it('maps each recorded plan name back to its batch and operation', () => {
    const executed = {
      type: 'air' as const,
      name: 'AIR/1',
      isExecuted: true,
      planName: 'AIR/1/DYN-SAT-01',
    };
    const pending = { type: 'ground' as const, name: 'GND/1', isExecuted: false };

    const sources = buildPlanSources([batch(), batch({ operations: [pending, executed] })]);

    expect([...sources.keys()]).toEqual(['AIR/1/DYN-SAT-01']);
    expect(sources.get('AIR/1/DYN-SAT-01')).toEqual({ batchIndex: 1, operation: executed });
  });
});
