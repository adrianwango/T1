import { formatUnits, parseUnits } from 'viem';
import { USDC_DECIMALS } from '@flowcap/sdk';

/** USDC amounts always use the 6-decimal ERC-20 view. Never mix with the 18-decimal native view. */
export function fmtUsdc(raw: bigint, maxFrac = 4): string {
  const s = formatUnits(raw, USDC_DECIMALS);
  const [w, f = ''] = s.split('.');
  const frac = f.slice(0, maxFrac).replace(/0+$/, '');
  const minFrac = frac.length < 2 ? (f + '00').slice(0, 2) : frac;
  return `${Number(w).toLocaleString('en-US')}.${minFrac}`;
}

export function parseUsdc(value: string): bigint | null {
  const v = value.trim();
  if (!/^\d+(\.\d{0,6})?$/.test(v)) return null;
  return parseUnits(v, USDC_DECIMALS);
}

export const shortAddr = (a: string) => `${a.slice(0, 6)}…${a.slice(-4)}`;

export function timeAgo(tsSec: number): string {
  const d = Math.max(0, Math.floor(Date.now() / 1000) - tsSec);
  if (d < 60) return `${d}s ago`;
  if (d < 3600) return `${Math.floor(d / 60)}m ago`;
  if (d < 86400) return `${Math.floor(d / 3600)}h ago`;
  return `${Math.floor(d / 86400)}d ago`;
}

export function parseOnchainError(error: unknown): string | null {
  const e = error as { code?: number; shortMessage?: string; message?: string } | undefined;
  const message = (e?.shortMessage ?? e?.message ?? '').toLowerCase();
  if (e?.code === 4001 || message.includes('user rejected') || message.includes('user denied')) return null;
  if (message.includes('insufficient funds') || message.includes('exceeds balance')) return 'Insufficient balance for this transaction.';
  if (message.includes('reverted')) return 'The vault rejected this transaction. Check the values and try again.';
  if (message.includes('network') || message.includes('timeout')) return 'Network issue. Check your connection and retry.';
  return 'Something went wrong. Please try again.';
}
