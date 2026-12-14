import { Loader2 } from 'lucide-react';
import type { ButtonHTMLAttributes, InputHTMLAttributes, ReactNode } from 'react';
import { clsx } from 'clsx';

type Variant = 'primary' | 'ghost' | 'danger';

export function Button({
  variant = 'primary',
  loading,
  className,
  children,
  disabled,
  ...rest
}: ButtonHTMLAttributes<HTMLButtonElement> & { variant?: Variant; loading?: boolean }) {
  const styles: Record<Variant, string> = {
    primary: 'bg-accent text-[#0d1b2f] hover:bg-accent-hover',
    ghost: 'bg-white/5 text-ink-2 hover:bg-white/10 border border-white/10',
    danger: 'bg-danger/15 text-danger hover:bg-danger/25 border border-danger/40',
  };
  return (
    <button
      {...rest}
      disabled={disabled || loading}
      className={clsx(
        'inline-flex min-h-11 items-center justify-center gap-2 rounded-xl px-4 text-sm font-semibold transition-colors disabled:cursor-not-allowed disabled:opacity-50',
        styles[variant],
        className,
      )}
    >
      {loading && <Loader2 className="h-4 w-4 animate-spin" aria-hidden />}
      {children}
    </button>
  );
}

export function Field({
  label,
  hint,
  suffix,
  className,
  ...rest
}: InputHTMLAttributes<HTMLInputElement> & { label: string; hint?: string; suffix?: string }) {
  return (
    <label className={clsx('block', className)}>
      <span className="mb-1.5 block text-[11px] font-semibold uppercase tracking-[0.08em] text-subtle">{label}</span>
      <span className="flex items-center rounded-xl border border-white/10 bg-black/20 focus-within:border-accent">
        <input
          {...rest}
          className="num min-h-11 w-full bg-transparent px-3 text-sm text-ink outline-none placeholder:text-subtle"
        />
        {suffix && <span className="pr-3 text-xs text-subtle">{suffix}</span>}
      </span>
      {hint && <span className="mt-1 block text-xs text-subtle">{hint}</span>}
    </label>
  );
}

export function Pill({ tone, children }: { tone: 'ok' | 'warn' | 'bad' | 'neutral'; children: ReactNode }) {
  const tones = {
    ok: 'bg-success/15 text-success',
    warn: 'bg-warn/15 text-warn',
    bad: 'bg-danger/15 text-danger',
    neutral: 'bg-white/10 text-muted',
  };
  return <span className={clsx('inline-flex items-center rounded-full px-2.5 py-1 text-xs font-medium', tones[tone])}>{children}</span>;
}

export function SectionTitle({ children, action }: { children: ReactNode; action?: ReactNode }) {
  return (
    <div className="mb-4 flex items-center justify-between gap-3">
      <h2 className="display text-lg font-semibold text-ink">{children}</h2>
      {action}
    </div>
  );
}

export function UsageBar({ label, used, cap, format }: { label: string; used: bigint; cap: bigint; format: (n: bigint) => string }) {
  const ratio = cap === 0n ? 0 : Math.min(1, Number((used * 10_000n) / cap) / 10_000);
  const tone = ratio >= 0.8 ? 'bg-danger' : ratio >= 0.5 ? 'bg-warn' : 'bg-accent';
  return (
    <div>
      <div className="mb-1 flex items-baseline justify-between text-xs">
        <span className="text-subtle">{label}</span>
        <span className="num text-ink-2">
          {format(used)} <span className="text-subtle">/ {format(cap)}</span>
        </span>
      </div>
      <div className="h-1.5 overflow-hidden rounded-full bg-white/10" role="progressbar" aria-valuenow={Math.round(ratio * 100)} aria-valuemin={0} aria-valuemax={100} aria-label={label}>
        <div className={clsx('h-full rounded-full transition-[width] duration-500', tone)} style={{ width: `${ratio * 100}%` }} />
      </div>
    </div>
  );
}
