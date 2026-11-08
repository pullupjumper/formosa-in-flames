import type { ReactNode } from 'react';
import type {
  ScheduleDebugData,
  ScheduleOperation,
  ScheduleOperationBatch,
  ScheduleReconEntry,
} from '@/types/generated';
import { useState } from 'react';
import { Panel } from '@pages/control-panel/components/shared/Panel';
import { formatTimestamp } from '@pages/control-panel/logic/format';
import {
  type BatchState,
  type ReconState,
  type TimeRange,
  buildTimeTicks,
  calculatePercent,
  calculateTimeRange,
  formatDuration,
  resolveBatchState,
  resolveReconState,
} from '@pages/control-panel/logic/scheduleTimeline';

// ============================================================================
// ScheduleTab — edit-mode timeline of China's recon queue and the operation
// batches each finished recon triggers, for debugging strike timing
// ============================================================================
interface ScheduleTabProps {
  schedule: ScheduleDebugData;
}

type Selection = { kind: 'recon'; index: number } | { kind: 'batch'; index: number } | null;

const ZOOM_LEVELS = [1, 2, 4, 8];
const TICKS_PER_SCREEN = 8;

const RECON_BAR_CLASSES: Record<ReconState, string> = {
  scheduled: 'border border-aip-link bg-aip-link/20',
  active: 'bg-aip-link',
  finished: 'bg-text-secondary/50',
};

const BATCH_WINDOW_CLASSES: Record<BatchState, string> = {
  waiting: 'border border-dashed border-text-secondary bg-transparent',
  'in-window': 'bg-status-warning',
  expired: 'bg-status-danger',
  executed: 'bg-status-success',
};

const LEGEND: { label: string; className: string }[] = [
  { label: 'Recon scheduled', className: RECON_BAR_CLASSES.scheduled },
  { label: 'Recon active', className: RECON_BAR_CLASSES.active },
  { label: 'Recon finished', className: RECON_BAR_CLASSES.finished },
  { label: 'Window waiting', className: BATCH_WINDOW_CLASSES.waiting },
  { label: 'Window open', className: BATCH_WINDOW_CLASSES['in-window'] },
  { label: 'Window expired', className: BATCH_WINDOW_CLASSES.expired },
  { label: 'Batch executed', className: BATCH_WINDOW_CLASSES.executed },
];

export function ScheduleTab({ schedule }: ScheduleTabProps) {
  const [zoom, setZoom] = useState(1);
  const [selection, setSelection] = useState<Selection>(null);
  const { currentTime, reconEntries, operationBatches } = schedule;
  const range = calculateTimeRange(schedule);
  const ticks = buildTimeTicks(range, TICKS_PER_SCREEN * zoom);
  const nowPercent = calculatePercent(currentTime, range);

  const isSelected = (kind: 'recon' | 'batch', index: number) =>
    selection?.kind === kind && selection.index === index;
  const handleSelect = (kind: 'recon' | 'batch', index: number) =>
    setSelection(isSelected(kind, index) ? null : { kind, index });

  return (
    <div className="h-full overflow-y-auto bg-aip-pane p-3">
      <div className="flex flex-col gap-3">
        <Panel title="Schedule" badge={`NOW ${formatTimestamp(currentTime)} Z`}>
          <div className="mb-3 flex flex-wrap items-center gap-x-4 gap-y-2 text-[11px]">
            <div className="flex gap-1">
              {ZOOM_LEVELS.map((level) => (
                <button
                  key={level}
                  type="button"
                  className={`px-2 py-0.5 font-mono ${
                    zoom === level
                      ? 'bg-aip-link text-white'
                      : 'bg-aip-card text-text-secondary hover:text-text-primary'
                  }`}
                  onClick={() => setZoom(level)}
                >
                  {level}x
                </button>
              ))}
            </div>
            {LEGEND.map((item) => (
              <span key={item.label} className="flex items-center gap-1.5 text-text-secondary">
                <span className={`inline-block h-2.5 w-4 ${item.className}`} />
                {item.label}
              </span>
            ))}
          </div>

          <div className="overflow-x-auto">
            <div style={{ minWidth: `${zoom * 100}%` }}>
              <TimelineRow label="">
                {ticks.map((tick) => (
                  <span
                    key={tick.time}
                    className="absolute top-0 -translate-x-1/2 whitespace-nowrap font-mono text-[10px] text-text-secondary"
                    style={{ left: `${calculatePercent(tick.time, range)}%` }}
                  >
                    {tick.label}
                  </span>
                ))}
              </TimelineRow>

              <GroupHeader title="Recon Queue" count={reconEntries.length} />
              {reconEntries.map((entry, index) => (
                <TimelineRow
                  key={`recon-${index}`}
                  label={`${entry.type} ${entry.label}`}
                  nowPercent={nowPercent}
                  isSelected={isSelected('recon', index)}
                  onClick={() => handleSelect('recon', index)}
                >
                  <ReconMark entry={entry} range={range} currentTime={currentTime} />
                </TimelineRow>
              ))}

              <GroupHeader title="Operation Batches" count={operationBatches.length} />
              {operationBatches.map((batch, index) => (
                <BatchRows
                  key={`batch-${index}`}
                  batch={batch}
                  index={index}
                  range={range}
                  currentTime={currentTime}
                  nowPercent={nowPercent}
                  isSelected={isSelected('batch', index)}
                  onClick={() => handleSelect('batch', index)}
                />
              ))}
            </div>
          </div>
        </Panel>

        {selection?.kind === 'recon' && reconEntries[selection.index] && (
          <ReconDetails entry={reconEntries[selection.index]} currentTime={currentTime} />
        )}
        {selection?.kind === 'batch' && operationBatches[selection.index] && (
          <BatchDetails
            batch={operationBatches[selection.index]}
            index={selection.index}
            currentTime={currentTime}
          />
        )}
      </div>
    </div>
  );
}

// ============================================================================
// Rows
// ============================================================================
interface TimelineRowProps {
  label: ReactNode;
  /** Omitted on the tick header, so the line does not cross the labels */
  nowPercent?: number;
  isSelected?: boolean;
  isSubRow?: boolean;
  onClick?: () => void;
  children?: ReactNode;
}

/** Sticky label column on the left, a positioned track on the right */
function TimelineRow({
  label,
  nowPercent,
  isSelected = false,
  isSubRow = false,
  onClick,
  children,
}: TimelineRowProps) {
  return (
    <div
      className={`flex ${isSubRow ? 'h-5' : 'h-7'} ${onClick ? 'cursor-pointer hover:bg-aip-card' : ''} ${
        isSelected ? 'bg-aip-card' : ''
      }`}
      onClick={onClick}
    >
      <div
        className={`sticky left-0 z-10 flex w-60 shrink-0 items-center truncate border-r border-aip-border bg-aip-panel pr-2 font-mono text-[11px] ${
          isSubRow ? 'pl-6 text-text-secondary' : 'pl-1 text-text-primary'
        }`}
      >
        <span className="truncate">{label}</span>
      </div>
      <div className="relative flex-1 border-b border-aip-border/60">
        {children}
        {nowPercent !== undefined && (
          <div
            className="pointer-events-none absolute inset-y-0 w-px bg-status-danger"
            style={{ left: `${nowPercent}%` }}
          />
        )}
      </div>
    </div>
  );
}

function GroupHeader({ title, count }: { title: string; count: number }) {
  return (
    <div className="sticky left-0 mt-2 py-1 text-[11px] font-semibold uppercase tracking-wide text-aip-link">
      {title} ({count})
    </div>
  );
}

function ReconMark({
  entry,
  range,
  currentTime,
}: {
  entry: ScheduleReconEntry;
  range: TimeRange;
  currentTime: number;
}) {
  const state = resolveReconState(entry, currentTime);
  const end = calculatePercent(entry.endTime, range);
  const title = `${entry.label}: ${formatTimestamp(entry.startTime)} -> ${formatTimestamp(entry.endTime)} (${state})`;

  if (entry.startTime === undefined) {
    return <Diamond percent={end} className={RECON_BAR_CLASSES[state]} title={title} />;
  }

  const start = calculatePercent(entry.startTime, range);
  return (
    <div
      className={`absolute top-1.5 bottom-1.5 min-w-0.5 ${RECON_BAR_CLASSES[state]}`}
      style={{ left: `${start}%`, width: `${end - start}%` }}
      title={title}
    />
  );
}

interface BatchRowsProps {
  batch: ScheduleOperationBatch;
  index: number;
  range: TimeRange;
  currentTime: number;
  nowPercent: number;
  isSelected: boolean;
  onClick: () => void;
}

/** The batch on one row (recon -> delay -> window), then one sub-row per operation */
function BatchRows({
  batch,
  index,
  range,
  currentTime,
  nowPercent,
  isSelected,
  onClick,
}: BatchRowsProps) {
  const state = resolveBatchState(batch, currentTime);
  const recon = calculatePercent(batch.reconTime, range);
  const trigger = calculatePercent(batch.triggerTime, range);
  const windowEnd = calculatePercent(batch.windowEndTime, range);

  return (
    <>
      <TimelineRow
        label={`#${index + 1} ${batch.type} @ ${formatTimestamp(batch.reconTime).slice(11, 16)}`}
        nowPercent={nowPercent}
        isSelected={isSelected}
        onClick={onClick}
      >
        <div
          className="absolute top-1/2 h-px bg-text-secondary"
          style={{ left: `${recon}%`, width: `${trigger - recon}%` }}
          title={`delay ${formatDuration(batch.triggerTime - batch.reconTime)}`}
        />
        <div
          className={`absolute top-2 bottom-2 min-w-0.5 ${BATCH_WINDOW_CLASSES[state]}`}
          style={{ left: `${trigger}%`, width: `${windowEnd - trigger}%` }}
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
          label={`${operation.type} ${operation.name}`}
          nowPercent={nowPercent}
          isSubRow
          isSelected={isSelected}
          onClick={onClick}
        >
          <div
            className={`absolute top-1/2 size-2 -translate-x-1/2 -translate-y-1/2 rounded-full ${operationDotClass(operation, state)}`}
            style={{ left: `${trigger}%` }}
            title={`${operation.name}: ${operation.isExecuted ? 'executed' : 'pending'}`}
          />
        </TimelineRow>
      ))}
    </>
  );
}

function operationDotClass(operation: ScheduleOperation, batchState: BatchState): string {
  if (operation.isExecuted) return 'bg-status-success';
  return batchState === 'expired' ? 'bg-status-danger' : 'bg-status-warning';
}

function Diamond({
  percent,
  className,
  title,
}: {
  percent: number;
  className: string;
  title: string;
}) {
  return (
    <div
      className={`absolute top-1/2 size-2.5 -translate-x-1/2 -translate-y-1/2 rotate-45 ${className}`}
      style={{ left: `${percent}%` }}
      title={title}
    />
  );
}

// ============================================================================
// Details
// ============================================================================
function ReconDetails({ entry, currentTime }: { entry: ScheduleReconEntry; currentTime: number }) {
  return (
    <DetailsPanel title={`Recon: ${entry.type} ${entry.label}`}>
      <DetailRow label="State" value={resolveReconState(entry, currentTime)} />
      <DetailRow label="Objective" value={entry.reconObjectiveId ?? '-'} />
      <DetailRow label="Takeoff" value={formatTimestamp(entry.startTime)} />
      <DetailRow label="End" value={formatTimestamp(entry.endTime)} />
      <DetailRow
        label="Launched"
        value={entry.hasLaunched === undefined ? '-' : String(entry.hasLaunched)}
      />
      <DetailRow label="Finished" value={String(entry.isFinished)} />
      <DetailRow label="Ops scheduled" value={String(entry.hasScheduledOperations)} />
      <DetailRow label="Unit GUID" value={entry.unitGUID ?? '-'} />
    </DetailsPanel>
  );
}

function BatchDetails({
  batch,
  index,
  currentTime,
}: {
  batch: ScheduleOperationBatch;
  index: number;
  currentTime: number;
}) {
  const state = resolveBatchState(batch, currentTime);
  return (
    <DetailsPanel title={`Batch #${index + 1}: ${batch.type}`}>
      <DetailRow label="State" value={state} tone={state === 'expired' ? 'danger' : 'default'} />
      <DetailRow label="Recon" value={formatTimestamp(batch.reconTime)} />
      <DetailRow
        label="Trigger"
        value={`${formatTimestamp(batch.triggerTime)} (+${formatDuration(batch.triggerTime - batch.reconTime)})`}
      />
      <DetailRow label="Window end" value={formatTimestamp(batch.windowEndTime)} />
      {batch.operations.map((operation, operationIndex) => (
        <DetailRow
          key={operationIndex}
          label={`${operation.type} op`}
          value={`${operation.name} ${operation.isExecuted ? '[executed]' : '[pending]'}`}
          tone={operation.isExecuted ? 'default' : 'warning'}
        />
      ))}
    </DetailsPanel>
  );
}

const DETAIL_TONES = {
  default: 'text-text-primary',
  danger: 'text-status-danger',
  warning: 'text-status-warning',
};

function DetailsPanel({ title, children }: { title: string; children: ReactNode }) {
  return (
    <Panel title={title}>
      <div className="grid grid-cols-[9rem_minmax(0,1fr)] gap-x-4 gap-y-1.5 text-xs">
        {children}
      </div>
    </Panel>
  );
}

function DetailRow({
  label,
  value,
  tone = 'default',
}: {
  label: string;
  value: string;
  tone?: keyof typeof DETAIL_TONES;
}) {
  return (
    <>
      <span className="text-text-secondary">{label}</span>
      <span className={`break-all font-mono ${DETAIL_TONES[tone]}`}>{value}</span>
    </>
  );
}
