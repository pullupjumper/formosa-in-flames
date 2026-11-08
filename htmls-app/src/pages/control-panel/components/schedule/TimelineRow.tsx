import type { ReactNode } from 'react';

// ============================================================================
// Timeline primitives — a row is a sticky label plus a track that children
// position on by percent of the schedule's time range
// ============================================================================
interface TimelineRowProps {
  /** Element id, so a jump can scroll the row into view */
  id?: string;
  label: ReactNode;
  /** Omitted on the tick header, so the line does not cross the labels */
  nowPercent?: number;
  isSelected?: boolean;
  isSubRow?: boolean;
  onClick?: () => void;
  children?: ReactNode;
}

export function TimelineRow({
  id,
  label,
  nowPercent,
  isSelected = false,
  isSubRow = false,
  onClick,
  children,
}: TimelineRowProps) {
  return (
    <div
      id={id}
      className={`flex ${isSubRow ? 'h-5' : 'h-7'} ${onClick ? 'cursor-pointer hover:bg-aip-card' : ''} ${
        isSelected ? 'bg-aip-card' : ''
      }`}
      onClick={onClick}
    >
      <div
        className={`sticky left-0 z-10 flex w-72 shrink-0 items-center gap-1.5 border-r border-aip-border bg-aip-panel pr-2 font-mono text-[11px] ${
          isSubRow ? 'pl-6 text-text-secondary' : 'pl-1 text-text-primary'
        }`}
      >
        {label}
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

interface GroupHeaderProps {
  title: string;
  count: number;
}

export function GroupHeader({ title, count }: GroupHeaderProps) {
  return (
    <div className="sticky left-0 mt-2 py-1 text-[11px] font-semibold uppercase tracking-wide text-aip-link">
      {title} ({count})
    </div>
  );
}

interface MarkProps {
  percent: number;
  className: string;
  title: string;
}

export function Diamond({ percent, className, title }: MarkProps) {
  return (
    <div
      className={`absolute top-1/2 size-2.5 -translate-x-1/2 -translate-y-1/2 rotate-45 ${className}`}
      style={{ left: `${percent}%` }}
      title={title}
    />
  );
}

export function Dot({ percent, className, title }: MarkProps) {
  return (
    <div
      className={`absolute top-1/2 size-2 -translate-x-1/2 -translate-y-1/2 rounded-full ${className}`}
      style={{ left: `${percent}%` }}
      title={title}
    />
  );
}

/** Thin vertical stroke, e.g. a loadout-ready time */
export function Tick({ percent, className, title }: MarkProps) {
  return (
    <div
      className={`absolute inset-y-1 w-0.5 -translate-x-1/2 ${className}`}
      style={{ left: `${percent}%` }}
      title={title}
    />
  );
}

interface BarProps {
  startPercent: number;
  endPercent: number;
  className: string;
  title: string;
  /** Tailwind inset classes; a thinner bar reads as a span rather than an event */
  insetClassName?: string;
}

export function Bar({
  startPercent,
  endPercent,
  className,
  title,
  insetClassName = 'top-1.5 bottom-1.5',
}: BarProps) {
  return (
    <div
      className={`absolute min-w-0.5 ${insetClassName} ${className}`}
      style={{ left: `${startPercent}%`, width: `${endPercent - startPercent}%` }}
      title={title}
    />
  );
}

interface ExpandToggleProps {
  isExpanded: boolean;
}

export function ExpandToggle({ isExpanded }: ExpandToggleProps) {
  return <span className="w-3 shrink-0 text-text-secondary">{isExpanded ? '-' : '+'}</span>;
}

export function DynamicBadge() {
  return (
    <span
      className="shrink-0 bg-accent-blue px-1 text-[9px] font-bold text-white"
      title="Inserted by recon-triggered dynamic operations"
    >
      DYN
    </span>
  );
}
