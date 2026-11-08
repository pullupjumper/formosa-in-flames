import type {
  ScheduleDebugData,
  ScheduleMatrix,
  ScheduleOperation,
  ScheduleOperationBatch,
  ScheduleReconEntry,
  ScheduleWave,
} from '@/types/generated';

// ============================================================================
// Schedule timeline — pure geometry and states for the edit-mode schedule tab
// ============================================================================
export interface TimeRange {
  start: number;
  end: number;
}

export interface TimeTick {
  time: number;
  label: string;
}

export type ReconState = 'scheduled' | 'active' | 'finished';
export type BatchState = 'waiting' | 'in-window' | 'expired' | 'executed';
export type WaveState = 'inactive' | 'activated' | 'launched';
export type MatrixState = 'inactive' | 'activated' | 'in-position' | 'finished';

const MINUTE = 60;
const HOUR = 60 * MINUTE;
const TICK_STEPS = [
  5 * MINUTE,
  15 * MINUTE,
  30 * MINUTE,
  HOUR,
  2 * HOUR,
  3 * HOUR,
  6 * HOUR,
  12 * HOUR,
  24 * HOUR,
];
/** Empty schedules still show an hour either side of now */
const EMPTY_HALF_SPAN = HOUR;
const PADDING_RATIO = 0.03;

/** Every time on the timeline, so the range covers bars, markers and the now line */
function collectTimes({
  currentTime,
  reconEntries,
  operationBatches,
  airWaves,
  fireSupportMatrices,
}: ScheduleDebugData): number[] {
  const times = [currentTime];
  for (const entry of reconEntries) {
    if (entry.startTime !== undefined) times.push(entry.startTime);
    times.push(entry.endTime);
  }
  for (const batch of operationBatches) {
    times.push(batch.reconTime, batch.windowEndTime);
  }
  for (const wave of airWaves) times.push(...collectWaveTimes(wave));
  for (const matrix of fireSupportMatrices) times.push(...collectMatrixTimes(matrix));
  return times;
}

/** Every role takeoff in the wave */
export function collectWaveTimes(wave: ScheduleWave): number[] {
  return wave.packages.flatMap((schedulePackage) =>
    schedulePackage.roles.map((role) => role.startTime)
  );
}

/** Every task fire time in the matrix */
export function collectMatrixTimes(matrix: ScheduleMatrix): number[] {
  return matrix.tasks.map((task) => task.startTime);
}

/** Earliest and latest of the times, or null when there are none */
export function calculateSpan(times: number[]): TimeRange | null {
  if (times.length === 0) return null;
  return { start: Math.min(...times), end: Math.max(...times) };
}

export function calculateTimeRange(data: ScheduleDebugData): TimeRange {
  const times = collectTimes(data);
  const start = Math.min(...times);
  const end = Math.max(...times);
  if (end - start < MINUTE) {
    return { start: data.currentTime - EMPTY_HALF_SPAN, end: data.currentTime + EMPTY_HALF_SPAN };
  }
  const padding = (end - start) * PADDING_RATIO;
  return { start: start - padding, end: end + padding };
}

/** Position of a time along the range, 0 to 100 */
export function calculatePercent(time: number, range: TimeRange): number {
  return ((time - range.start) / (range.end - range.start)) * 100;
}

/** Ticks on round UTC boundaries, the step chosen so about `targetCount` fit */
export function buildTimeTicks(range: TimeRange, targetCount: number): TimeTick[] {
  const span = range.end - range.start;
  const step =
    TICK_STEPS.find((candidate) => span / candidate <= targetCount) ?? TICK_STEPS.at(-1)!;
  const ticks: TimeTick[] = [];
  for (let time = Math.ceil(range.start / step) * step; time <= range.end; time += step) {
    ticks.push({ time, label: formatTickLabel(time, step) });
  }
  return ticks;
}

function formatTickLabel(time: number, step: number): string {
  const date = new Date(time * 1000);
  const clock = `${pad(date.getUTCHours())}:${pad(date.getUTCMinutes())}`;
  const isMidnight = date.getUTCHours() === 0 && date.getUTCMinutes() === 0;
  if (isMidnight || step >= 24 * HOUR) {
    return `${pad(date.getUTCMonth() + 1)}/${pad(date.getUTCDate())} ${clock}`;
  }
  return clock;
}

function pad(value: number): string {
  return String(value).padStart(2, '0');
}

export function resolveReconState(entry: ScheduleReconEntry, currentTime: number): ReconState {
  if (entry.isFinished) return 'finished';
  const startTime = entry.startTime ?? entry.endTime;
  return currentTime < startTime ? 'scheduled' : 'active';
}

export function resolveBatchState(batch: ScheduleOperationBatch, currentTime: number): BatchState {
  if (batch.isExecuted) return 'executed';
  if (currentTime < batch.triggerTime) return 'waiting';
  if (currentTime > batch.windowEndTime) return 'expired';
  return 'in-window';
}

export function resolveWaveState(wave: ScheduleWave): WaveState {
  if (wave.hasLaunched) return 'launched';
  return wave.isActivated ? 'activated' : 'inactive';
}

export function resolveMatrixState(matrix: ScheduleMatrix): MatrixState {
  if (matrix.isFinished) return 'finished';
  if (!matrix.isActivated) return 'inactive';
  return matrix.allLaunchersInPosition ? 'in-position' : 'activated';
}

/** Where a recon-triggered operation came from */
export interface PlanSource {
  batchIndex: number;
  operation: ScheduleOperation;
}

/** Recon-triggered operations keyed by the ATO wave or FSEM name they were inserted as */
export function buildPlanSources(batches: ScheduleOperationBatch[]): Map<string, PlanSource> {
  const sources = new Map<string, PlanSource>();
  batches.forEach((batch, batchIndex) => {
    for (const operation of batch.operations) {
      if (operation.planName) sources.set(operation.planName, { batchIndex, operation });
    }
  });
  return sources;
}

/** Length in seconds as `1h05m` / `12m` / `30s` */
export function formatDuration(seconds: number): string {
  if (seconds < MINUTE) return `${seconds}s`;
  const hours = Math.floor(seconds / HOUR);
  const minutes = Math.floor((seconds % HOUR) / MINUTE);
  return hours > 0 ? `${hours}h${pad(minutes)}m` : `${minutes}m`;
}
