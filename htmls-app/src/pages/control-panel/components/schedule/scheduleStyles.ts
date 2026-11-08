import type {
  BatchState,
  MatrixState,
  ReconState,
  WaveState,
} from '@pages/control-panel/logic/scheduleTimeline';

// ============================================================================
// Schedule colours — one Tailwind class per state, shared by rows and legend
// ============================================================================
export const RECON_CLASSES: Record<ReconState, string> = {
  scheduled: 'border border-aip-link bg-aip-link/20',
  active: 'bg-aip-link',
  finished: 'bg-text-secondary/50',
};

export const BATCH_WINDOW_CLASSES: Record<BatchState, string> = {
  waiting: 'border border-dashed border-text-secondary bg-transparent',
  'in-window': 'bg-status-warning',
  expired: 'bg-status-danger',
  executed: 'bg-status-success',
};

export const WAVE_CLASSES: Record<WaveState, string> = {
  inactive: 'border border-dashed border-text-secondary bg-transparent',
  activated: 'bg-aip-link/60',
  launched: 'bg-status-success/70',
};

export const MATRIX_CLASSES: Record<MatrixState, string> = {
  inactive: 'border border-dashed border-text-secondary bg-transparent',
  activated: 'bg-aip-link/60',
  'in-position': 'bg-status-warning/80',
  finished: 'bg-status-success/70',
};

export const DONE_DOT_CLASS = 'bg-status-success';
export const PENDING_DOT_CLASS = 'bg-text-secondary';
export const READY_TICK_CLASS = 'bg-aip-link';

export interface LegendItem {
  label: string;
  className: string;
}

export const LEGEND_GROUPS: { title: string; items: LegendItem[] }[] = [
  {
    title: 'Recon',
    items: [
      { label: 'scheduled', className: RECON_CLASSES.scheduled },
      { label: 'active', className: RECON_CLASSES.active },
      { label: 'finished', className: RECON_CLASSES.finished },
    ],
  },
  {
    title: 'Batch window',
    items: [
      { label: 'waiting', className: BATCH_WINDOW_CLASSES.waiting },
      { label: 'open', className: BATCH_WINDOW_CLASSES['in-window'] },
      { label: 'expired', className: BATCH_WINDOW_CLASSES.expired },
      { label: 'executed', className: BATCH_WINDOW_CLASSES.executed },
    ],
  },
  {
    title: 'ATO / FSP',
    items: [
      { label: 'inactive', className: WAVE_CLASSES.inactive },
      { label: 'activated', className: WAVE_CLASSES.activated },
      { label: 'in position', className: MATRIX_CLASSES['in-position'] },
      { label: 'launched / finished', className: WAVE_CLASSES.launched },
      { label: 'loadout ready', className: READY_TICK_CLASS },
    ],
  },
];
