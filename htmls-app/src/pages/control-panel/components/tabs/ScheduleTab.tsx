import type { ScheduleDebugData, ScheduleOperation } from '@/types/generated';
import { useEffect, useRef, useState } from 'react';
import { Panel } from '@pages/control-panel/components/shared/Panel';
import { formatTimestamp } from '@pages/control-panel/logic/format';
import {
  type PlanSource,
  buildPlanSources,
  buildTimeTicks,
  calculatePercent,
  calculateTimeRange,
  resolveMatrixState,
  resolveReconState,
  resolveWaveState,
} from '@pages/control-panel/logic/scheduleTimeline';
import { GroupHeader, TimelineRow } from '@pages/control-panel/components/schedule/TimelineRow';
import {
  type RowContext,
  BatchRows,
  MatrixRows,
  ReconRow,
  WaveRows,
} from '@pages/control-panel/components/schedule/ScheduleRows';
import {
  BatchDetails,
  MatrixDetails,
  ReconDetails,
  WaveDetails,
} from '@pages/control-panel/components/schedule/ScheduleDetails';
import { LEGEND_GROUPS } from '@pages/control-panel/components/schedule/scheduleStyles';
import {
  parseItemKey,
  toItemKey,
  toRowId,
} from '@pages/control-panel/components/schedule/scheduleItemKey';

// ============================================================================
// ScheduleTab — edit-mode timeline of China's recon queue, the operation
// batches each finished recon triggers, and the ATO and fire support plan
// those batches insert into, for debugging strike timing
// ============================================================================
interface ScheduleTabProps {
  schedule: ScheduleDebugData;
}

const ZOOM_LEVELS = [1, 2, 4, 8];
const TICKS_PER_SCREEN = 8;

export function ScheduleTab({ schedule }: ScheduleTabProps) {
  const [zoom, setZoom] = useState(1);
  const [selectedKey, setSelectedKey] = useState<string | null>(null);
  const [expandedKeys, setExpandedKeys] = useState<ReadonlySet<string>>(new Set());
  const [isDoneHidden, setIsDoneHidden] = useState(false);
  const scrollTargetRef = useRef<string | null>(null);

  const { currentTime, reconEntries, operationBatches, airWaves, fireSupportMatrices } = schedule;
  const range = calculateTimeRange(schedule);
  const ticks = buildTimeTicks(range, TICKS_PER_SCREEN * zoom);
  const planSources = buildPlanSources(operationBatches);

  // A jump re-renders first (expanding and un-hiding the target), then scrolls
  useEffect(() => {
    if (!scrollTargetRef.current) return;
    document
      .getElementById(toRowId(scrollTargetRef.current))
      ?.scrollIntoView({ block: 'center', inline: 'nearest' });
    scrollTargetRef.current = null;
  });

  const setExpanded = (itemKey: string, isExpanded: boolean) =>
    setExpandedKeys((previous) => {
      const next = new Set(previous);
      if (isExpanded) next.add(itemKey);
      else next.delete(itemKey);
      return next;
    });

  const handleSelect = (itemKey: string) => {
    const { kind } = parseItemKey(itemKey);
    if (kind === 'wave' || kind === 'matrix') setExpanded(itemKey, !expandedKeys.has(itemKey));
    setSelectedKey(selectedKey === itemKey ? null : itemKey);
  };

  const jumpTo = (itemKey: string) => {
    setIsDoneHidden(false);
    setExpanded(itemKey, true);
    setSelectedKey(itemKey);
    scrollTargetRef.current = itemKey;
  };
  const handleJumpToPlan = (operation: ScheduleOperation) =>
    jumpTo(toItemKey(operation.type === 'air' ? 'wave' : 'matrix', operation.planName ?? ''));
  const handleJumpToBatch = (batchIndex: number) => jumpTo(toItemKey('batch', batchIndex));

  const context: RowContext = {
    range,
    currentTime,
    nowPercent: calculatePercent(currentTime, range),
    selectedKey,
    onSelect: handleSelect,
  };

  const visibleRecon = reconEntries
    .map((entry, index) => ({ entry, index }))
    .filter(({ entry }) => !isDoneHidden || resolveReconState(entry, currentTime) !== 'finished');
  const visibleBatches = operationBatches
    .map((batch, index) => ({ batch, index }))
    .filter(({ batch }) => !isDoneHidden || !batch.isExecuted);
  const visibleWaves = airWaves.filter(
    (wave) => !isDoneHidden || resolveWaveState(wave) !== 'launched'
  );
  const visibleMatrices = fireSupportMatrices.filter(
    (matrix) => !isDoneHidden || resolveMatrixState(matrix) !== 'finished'
  );

  return (
    // The timeline box is the tab's only scroller; the tab itself never scrolls
    <div className="h-full bg-aip-pane p-3">
      <section className="flex h-full flex-col border border-aip-border bg-aip-panel">
        <div className="flex items-center gap-2 px-4 py-3">
          <span className="flex-1 text-[13px] font-bold text-text-primary">Schedule</span>
          <span className="font-mono text-[11px] text-aip-link">{`NOW ${formatTimestamp(currentTime)} Z`}</span>
        </div>
        <div className="flex flex-wrap items-center gap-x-5 gap-y-2 border-t border-aip-border px-3 py-2 text-[11px]">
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
          <label className="flex cursor-pointer items-center gap-1.5 text-text-secondary">
            <input
              type="checkbox"
              checked={isDoneHidden}
              onChange={(event) => setIsDoneHidden(event.target.checked)}
            />
            Hide done
          </label>
          {LEGEND_GROUPS.map((group) => (
            <span key={group.title} className="flex items-center gap-2 text-text-secondary">
              <span className="font-semibold text-text-primary">{group.title}</span>
              {group.items.map((item) => (
                <span key={item.label} className="flex items-center gap-1">
                  <span className={`inline-block h-2.5 w-4 ${item.className}`} />
                  {item.label}
                </span>
              ))}
            </span>
          ))}
        </div>

        <div className="flex min-h-0 flex-1 border-t border-aip-border">
          {/* Scrolls both ways itself: an overflow-x wrapper would otherwise trap the sticky tick header */}
          <div className="min-w-0 flex-1 overflow-auto px-3 pb-3">
            <div style={{ minWidth: `${zoom * 100}%` }}>
              <div className="sticky top-0 z-20 bg-aip-panel">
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
              </div>

              <GroupHeader title="Recon Queue" count={visibleRecon.length} />
              {visibleRecon.map(({ entry, index }) => (
                <ReconRow key={index} entry={entry} index={index} context={context} />
              ))}

              <GroupHeader title="Operation Batches" count={visibleBatches.length} />
              {visibleBatches.map(({ batch, index }) => (
                <BatchRows
                  key={index}
                  batch={batch}
                  index={index}
                  context={context}
                  onJumpToPlan={handleJumpToPlan}
                />
              ))}

              <GroupHeader title="ATO" count={visibleWaves.length} />
              {visibleWaves.map((wave) => (
                <WaveRows
                  key={wave.name}
                  item={wave}
                  context={context}
                  isExpanded={expandedKeys.has(toItemKey('wave', wave.name))}
                />
              ))}

              <GroupHeader title="Fire Support Plan" count={visibleMatrices.length} />
              {visibleMatrices.map((matrix) => (
                <MatrixRows
                  key={matrix.name}
                  item={matrix}
                  context={context}
                  isExpanded={expandedKeys.has(toItemKey('matrix', matrix.name))}
                />
              ))}
            </div>
          </div>

          {selectedKey && (
            <aside className="w-96 shrink-0 overflow-y-auto border-l border-aip-border">
              <SelectedDetails
                itemKey={selectedKey}
                schedule={schedule}
                planSources={planSources}
                onJumpToPlan={handleJumpToPlan}
                onJumpToBatch={handleJumpToBatch}
              />
            </aside>
          )}
        </div>
      </section>
    </div>
  );
}

interface SelectedDetailsProps {
  itemKey: string;
  schedule: ScheduleDebugData;
  planSources: Map<string, PlanSource>;
  onJumpToPlan: (operation: ScheduleOperation) => void;
  onJumpToBatch: (batchIndex: number) => void;
}

function SelectedDetails({
  itemKey,
  schedule,
  planSources,
  onJumpToPlan,
  onJumpToBatch,
}: SelectedDetailsProps) {
  const { kind, id } = parseItemKey(itemKey);

  if (kind === 'recon') {
    const entry = schedule.reconEntries[Number(id)];
    return entry && <ReconDetails entry={entry} currentTime={schedule.currentTime} />;
  }
  if (kind === 'batch') {
    const batch = schedule.operationBatches[Number(id)];
    return (
      batch && (
        <BatchDetails
          batch={batch}
          index={Number(id)}
          currentTime={schedule.currentTime}
          onJumpToPlan={onJumpToPlan}
        />
      )
    );
  }

  const wave = kind === 'wave' ? schedule.airWaves.find((item) => item.name === id) : undefined;
  if (wave) {
    return <WaveDetails wave={wave} source={planSources.get(id)} onJumpToBatch={onJumpToBatch} />;
  }
  const matrix =
    kind === 'matrix' ? schedule.fireSupportMatrices.find((item) => item.name === id) : undefined;
  if (matrix) {
    return (
      <MatrixDetails matrix={matrix} source={planSources.get(id)} onJumpToBatch={onJumpToBatch} />
    );
  }

  // A recorded plan name can outlive its plan entry, e.g. once a stale FSEM is retired
  return (
    <Panel title={`${kind === 'wave' ? 'ATO wave' : 'FSP matrix'}: ${id}`}>
      <span className="text-xs text-status-warning">No longer in the plan.</span>
    </Panel>
  );
}
