import type { ReactNode } from 'react';
import type {
  ScheduleMatrix,
  ScheduleOperation,
  ScheduleOperationBatch,
  ScheduleReconEntry,
  ScheduleWave,
} from '@/types/generated';
import { Panel } from '@pages/control-panel/components/shared/Panel';
import { formatTimestamp } from '@pages/control-panel/logic/format';
import {
  type PlanSource,
  formatDuration,
  resolveBatchState,
  resolveMatrixState,
  resolveReconState,
  resolveWaveState,
} from '@pages/control-panel/logic/scheduleTimeline';

// ============================================================================
// Schedule details — every field of the selected item, below the timeline
// ============================================================================
const DETAIL_TONES = {
  default: 'text-text-primary',
  danger: 'text-status-danger',
  warning: 'text-status-warning',
  success: 'text-status-success',
};

interface DetailsPanelProps {
  title: string;
  children: ReactNode;
}

function DetailsPanel({ title, children }: DetailsPanelProps) {
  return (
    <Panel title={title}>
      <div className="grid grid-cols-[9rem_minmax(0,1fr)] gap-x-4 gap-y-1.5 text-xs">
        {children}
      </div>
    </Panel>
  );
}

interface DetailRowProps {
  label: string;
  value: ReactNode;
  tone?: keyof typeof DETAIL_TONES;
}

function DetailRow({ label, value, tone = 'default' }: DetailRowProps) {
  return (
    <>
      <span className="text-text-secondary">{label}</span>
      <span className={`font-mono wrap-anywhere ${DETAIL_TONES[tone]}`}>{value}</span>
    </>
  );
}

interface LinkButtonProps {
  label: string;
  onClick: () => void;
}

function LinkButton({ label, onClick }: LinkButtonProps) {
  return (
    <button
      type="button"
      className="font-mono text-aip-link hover:text-accent-blue-hover hover:underline"
      onClick={onClick}
    >
      {label}
    </button>
  );
}

// ----------------------------------------------------------------------------
export function ReconDetails({
  entry,
  currentTime,
}: {
  entry: ScheduleReconEntry;
  currentTime: number;
}) {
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

interface BatchDetailsProps {
  batch: ScheduleOperationBatch;
  index: number;
  currentTime: number;
  onJumpToPlan: (operation: ScheduleOperation) => void;
}

export function BatchDetails({ batch, index, currentTime, onJumpToPlan }: BatchDetailsProps) {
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
          tone={operation.isExecuted ? 'default' : 'warning'}
          value={
            <>
              {operation.name} {operation.isExecuted ? '[executed]' : '[pending]'}
              {operation.planName && (
                <>
                  {' -> '}
                  <LinkButton label={operation.planName} onClick={() => onJumpToPlan(operation)} />
                </>
              )}
            </>
          }
        />
      ))}
    </DetailsPanel>
  );
}

interface SourceRowProps {
  source: PlanSource | undefined;
  isGenerated: boolean;
  onJumpToBatch: (batchIndex: number) => void;
}

/** Which batch inserted the plan; older saves did not record it */
function SourceRow({ source, isGenerated, onJumpToBatch }: SourceRowProps) {
  if (source) {
    return (
      <DetailRow
        label="Source"
        value={
          <LinkButton
            label={`Batch #${source.batchIndex + 1} (${source.operation.name})`}
            onClick={() => onJumpToBatch(source.batchIndex)}
          />
        }
      />
    );
  }
  return (
    <DetailRow
      label="Source"
      value={isGenerated ? 'dynamic, batch not recorded' : 'scenario plan'}
    />
  );
}

interface WaveDetailsProps {
  wave: ScheduleWave;
  source: PlanSource | undefined;
  onJumpToBatch: (batchIndex: number) => void;
}

export function WaveDetails({ wave, source, onJumpToBatch }: WaveDetailsProps) {
  const state = resolveWaveState(wave);
  return (
    <DetailsPanel title={`ATO wave: ${wave.name}`}>
      <DetailRow label="State" value={state} tone={state === 'launched' ? 'success' : 'default'} />
      <SourceRow source={source} isGenerated={wave.isGenerated} onJumpToBatch={onJumpToBatch} />
      {wave.packages.map((schedulePackage, packageIndex) => (
        <DetailRow
          key={packageIndex}
          label={`Package ${packageIndex + 1}`}
          tone={schedulePackage.hasLaunched ? 'success' : 'default'}
          value={
            <>
              <div>
                {schedulePackage.label} {schedulePackage.hasLaunched ? '[launched]' : '[waiting]'}
                {schedulePackage.readyTime !== undefined &&
                  ` ready ${formatTimestamp(schedulePackage.readyTime)}`}
              </div>
              {schedulePackage.roles.map((role) => (
                <div key={role.role} className="pl-3 text-text-secondary">
                  {`${role.role} ${formatTimestamp(role.startTime)} ${role.missionName ?? ''}`}
                </div>
              ))}
            </>
          }
        />
      ))}
    </DetailsPanel>
  );
}

interface MatrixDetailsProps {
  matrix: ScheduleMatrix;
  source: PlanSource | undefined;
  onJumpToBatch: (batchIndex: number) => void;
}

export function MatrixDetails({ matrix, source, onJumpToBatch }: MatrixDetailsProps) {
  const state = resolveMatrixState(matrix);
  return (
    <DetailsPanel title={`FSP matrix: ${matrix.name}`}>
      <DetailRow label="State" value={state} tone={state === 'finished' ? 'success' : 'default'} />
      <SourceRow source={source} isGenerated={matrix.isGenerated} onJumpToBatch={onJumpToBatch} />
      {matrix.tasks.map((task, taskIndex) => (
        <DetailRow
          key={taskIndex}
          label={task.name}
          tone={task.isFinished ? 'success' : 'default'}
          value={`${formatTimestamp(task.startTime)} ${task.missileSystemType} ${task.isFinished ? '[finished]' : '[pending]'}`}
        />
      ))}
    </DetailsPanel>
  );
}
