import type {
  ScheduleMatrix,
  ScheduleOperation,
  ScheduleOperationBatch,
  ScheduleReconEntry,
  ScheduleWave,
} from '@/types/generated';
import { formatTimestamp } from '@pages/control-panel/logic/format';
import {
  type BatchState,
  type TimeRange,
  calculatePercent,
  calculateSpan,
  collectMatrixTimes,
  collectWaveTimes,
  formatDuration,
  resolveBatchState,
  resolveMatrixState,
  resolveReconState,
  resolveWaveState,
} from '@pages/control-panel/logic/scheduleTimeline';
import {
  Bar,
  Diamond,
  Dot,
  DynamicBadge,
  ExpandToggle,
  Tick,
  TimelineRow,
} from '@pages/control-panel/components/schedule/TimelineRow';
import {
  BATCH_WINDOW_CLASSES,
  DONE_DOT_CLASS,
  MATRIX_CLASSES,
  PENDING_DOT_CLASS,
  READY_TICK_CLASS,
  RECON_CLASSES,
  WAVE_CLASSES,
} from '@pages/control-panel/components/schedule/scheduleStyles';
import { toItemKey, toRowId } from '@pages/control-panel/components/schedule/scheduleItemKey';

// ============================================================================
// Schedule rows — one component per group
// ============================================================================
/** What every row group needs to place marks and report clicks */
export interface RowContext {
  range: TimeRange;
  currentTime: number;
  nowPercent: number;
  selectedKey: string | null;
  onSelect: (itemKey: string) => void;
}

// ----------------------------------------------------------------------------
// Recon
// ----------------------------------------------------------------------------
interface ReconRowProps {
  entry: ScheduleReconEntry;
  index: number;
  context: RowContext;
}

export function ReconRow({ entry, index, context }: ReconRowProps) {
  const { range, currentTime } = context;
  const itemKey = toItemKey('recon', index);
  const state = resolveReconState(entry, currentTime);
  const end = calculatePercent(entry.endTime, range);
  const title = `${entry.label}: ${formatTimestamp(entry.startTime)} -> ${formatTimestamp(entry.endTime)} (${state})`;

  return (
    <TimelineRow
      id={toRowId(itemKey)}
      label={<span className="truncate">{`${entry.type} ${entry.label}`}</span>}
      nowPercent={context.nowPercent}
      isSelected={context.selectedKey === itemKey}
      onClick={() => context.onSelect(itemKey)}
    >
      {entry.startTime === undefined ? (
        <Diamond percent={end} className={RECON_CLASSES[state]} title={title} />
      ) : (
        <Bar
          startPercent={calculatePercent(entry.startTime, range)}
          endPercent={end}
          className={RECON_CLASSES[state]}
          title={title}
        />
      )}
    </TimelineRow>
  );
}

// ----------------------------------------------------------------------------
// Batches
// ----------------------------------------------------------------------------
interface BatchRowsProps {
  batch: ScheduleOperationBatch;
  index: number;
  context: RowContext;
  onJumpToPlan: (operation: ScheduleOperation) => void;
}

/** The batch on one row (recon -> delay -> window), then one sub-row per operation */
export function BatchRows({ batch, index, context, onJumpToPlan }: BatchRowsProps) {
  const { range, currentTime, nowPercent } = context;
  const itemKey = toItemKey('batch', index);
  const isSelected = context.selectedKey === itemKey;
  const state = resolveBatchState(batch, currentTime);
  const recon = calculatePercent(batch.reconTime, range);
  const trigger = calculatePercent(batch.triggerTime, range);
  const windowEnd = calculatePercent(batch.windowEndTime, range);

  return (
    <>
      <TimelineRow
        id={toRowId(itemKey)}
        label={
          <span className="truncate">
            {`#${index + 1} ${batch.type} @ ${formatTimestamp(batch.reconTime).slice(11, 16)}`}
          </span>
        }
        nowPercent={nowPercent}
        isSelected={isSelected}
        onClick={() => context.onSelect(itemKey)}
      >
        <Bar
          startPercent={recon}
          endPercent={trigger}
          className="bg-text-secondary"
          insetClassName="top-1/2 h-px"
          title={`delay ${formatDuration(batch.triggerTime - batch.reconTime)}`}
        />
        <Bar
          startPercent={trigger}
          endPercent={windowEnd}
          className={BATCH_WINDOW_CLASSES[state]}
          insetClassName="top-2 bottom-2"
          title={`window ${formatTimestamp(batch.triggerTime)} -> ${formatTimestamp(batch.windowEndTime)} (${state})`}
        />
        <Diamond
          percent={recon}
          className="bg-text-primary"
          title={`recon ${formatTimestamp(batch.reconTime)}`}
        />
      </TimelineRow>
      {batch.operations.map((operation, operationIndex) => (
        <TimelineRow
          key={operationIndex}
          label={<OperationLabel operation={operation} onJumpToPlan={onJumpToPlan} />}
          nowPercent={nowPercent}
          isSubRow
          isSelected={isSelected}
          onClick={() => context.onSelect(itemKey)}
        >
          <Dot
            percent={trigger}
            className={operationDotClass(operation, state)}
            title={`${operation.name}: ${operation.isExecuted ? `executed as ${operation.planName ?? '?'}` : 'pending'}`}
          />
        </TimelineRow>
      ))}
    </>
  );
}

interface OperationLabelProps {
  operation: ScheduleOperation;
  onJumpToPlan: (operation: ScheduleOperation) => void;
}

function OperationLabel({ operation, onJumpToPlan }: OperationLabelProps) {
  return (
    <>
      <span className="truncate">{`${operation.type} ${operation.name}`}</span>
      {operation.planName && (
        <button
          type="button"
          className="ml-auto shrink-0 text-aip-link hover:text-accent-blue-hover"
          title={`Go to ${operation.planName}`}
          onClick={(event) => {
            event.stopPropagation();
            onJumpToPlan(operation);
          }}
        >
          {operation.type === 'air' ? 'ATO' : 'FSP'} &gt;
        </button>
      )}
    </>
  );
}

function operationDotClass(operation: ScheduleOperation, batchState: BatchState): string {
  if (operation.isExecuted) return 'bg-status-success';
  return batchState === 'expired' ? 'bg-status-danger' : 'bg-status-warning';
}

// ----------------------------------------------------------------------------
// ATO waves and FSP matrices
// ----------------------------------------------------------------------------
interface PlanHeaderLabelProps {
  name: string;
  isGenerated: boolean;
  isExpanded: boolean;
}

function PlanHeaderLabel({ name, isGenerated, isExpanded }: PlanHeaderLabelProps) {
  return (
    <>
      <ExpandToggle isExpanded={isExpanded} />
      <span className="truncate">{name}</span>
      {isGenerated && <DynamicBadge />}
    </>
  );
}

interface PlanRowsProps<T> {
  item: T;
  context: RowContext;
  isExpanded: boolean;
}

export function WaveRows({ item: wave, context, isExpanded }: PlanRowsProps<ScheduleWave>) {
  const { range, nowPercent } = context;
  const itemKey = toItemKey('wave', wave.name);
  const isSelected = context.selectedKey === itemKey;
  const state = resolveWaveState(wave);
  const span = calculateSpan(collectWaveTimes(wave));

  return (
    <>
      <TimelineRow
        id={toRowId(itemKey)}
        label={
          <PlanHeaderLabel
            name={wave.name}
            isGenerated={wave.isGenerated}
            isExpanded={isExpanded}
          />
        }
        nowPercent={nowPercent}
        isSelected={isSelected}
        onClick={() => context.onSelect(itemKey)}
      >
        {span && (
          <Bar
            startPercent={calculatePercent(span.start, range)}
            endPercent={calculatePercent(span.end, range)}
            className={WAVE_CLASSES[state]}
            insetClassName="top-2 bottom-2"
            title={`${wave.name}: ${formatTimestamp(span.start)} -> ${formatTimestamp(span.end)} (${state})`}
          />
        )}
        {wave.packages.flatMap((schedulePackage, packageIndex) =>
          schedulePackage.roles.map((role) => (
            <Dot
              key={`${packageIndex}-${role.role}`}
              percent={calculatePercent(role.startTime, range)}
              className={schedulePackage.hasLaunched ? DONE_DOT_CLASS : PENDING_DOT_CLASS}
              title={`${role.missionName ?? role.role} takeoff ${formatTimestamp(role.startTime)}`}
            />
          ))
        )}
      </TimelineRow>
      {isExpanded &&
        wave.packages.map((schedulePackage, packageIndex) => (
          <TimelineRow
            key={packageIndex}
            label={<span className="truncate">{schedulePackage.label}</span>}
            nowPercent={nowPercent}
            isSubRow
            isSelected={isSelected}
            onClick={() => context.onSelect(itemKey)}
          >
            {schedulePackage.readyTime !== undefined && (
              <Tick
                percent={calculatePercent(schedulePackage.readyTime, range)}
                className={READY_TICK_CLASS}
                title={`loadout ready ${formatTimestamp(schedulePackage.readyTime)}`}
              />
            )}
            {schedulePackage.roles.map((role) => (
              <Dot
                key={role.role}
                percent={calculatePercent(role.startTime, range)}
                className={schedulePackage.hasLaunched ? DONE_DOT_CLASS : PENDING_DOT_CLASS}
                title={`${role.role} ${role.missionName ?? ''} takeoff ${formatTimestamp(role.startTime)}`}
              />
            ))}
          </TimelineRow>
        ))}
    </>
  );
}

export function MatrixRows({ item: matrix, context, isExpanded }: PlanRowsProps<ScheduleMatrix>) {
  const { range, nowPercent } = context;
  const itemKey = toItemKey('matrix', matrix.name);
  const isSelected = context.selectedKey === itemKey;
  const state = resolveMatrixState(matrix);
  const span = calculateSpan(collectMatrixTimes(matrix));

  return (
    <>
      <TimelineRow
        id={toRowId(itemKey)}
        label={
          <PlanHeaderLabel
            name={matrix.name}
            isGenerated={matrix.isGenerated}
            isExpanded={isExpanded}
          />
        }
        nowPercent={nowPercent}
        isSelected={isSelected}
        onClick={() => context.onSelect(itemKey)}
      >
        {span && (
          <Bar
            startPercent={calculatePercent(span.start, range)}
            endPercent={calculatePercent(span.end, range)}
            className={MATRIX_CLASSES[state]}
            insetClassName="top-2 bottom-2"
            title={`${matrix.name}: ${formatTimestamp(span.start)} -> ${formatTimestamp(span.end)} (${state})`}
          />
        )}
        {matrix.tasks.map((task, taskIndex) => (
          <Dot
            key={taskIndex}
            percent={calculatePercent(task.startTime, range)}
            className={task.isFinished ? DONE_DOT_CLASS : PENDING_DOT_CLASS}
            title={`${task.name} fire ${formatTimestamp(task.startTime)}`}
          />
        ))}
      </TimelineRow>
      {isExpanded &&
        matrix.tasks.map((task, taskIndex) => (
          <TimelineRow
            key={taskIndex}
            label={<span className="truncate">{`${task.name} (${task.missileSystemType})`}</span>}
            nowPercent={nowPercent}
            isSubRow
            isSelected={isSelected}
            onClick={() => context.onSelect(itemKey)}
          >
            <Dot
              percent={calculatePercent(task.startTime, range)}
              className={task.isFinished ? DONE_DOT_CLASS : PENDING_DOT_CLASS}
              title={`${task.name} fire ${formatTimestamp(task.startTime)}`}
            />
          </TimelineRow>
        ))}
    </>
  );
}
