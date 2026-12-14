import { useQuery } from '@tanstack/react-query';
import { ArrowDownToLine, ArrowUpFromLine, ExternalLink, OctagonX, ShieldAlert, Zap } from 'lucide-react';
import { type ReactNode, useMemo } from 'react';
import { usePublicClient } from 'wagmi';
import { ARC_TESTNET_EXPLORER, reasonName } from '@flowcap/sdk';
import type { GatewayHealth, GatewayReceipt } from '@/hooks/useGateway';
import type { ScanStatus, VaultEvent } from '@/hooks/useVaultEvents';
import { fmtUsdc, shortAddr, timeAgo } from '@/lib/format';
import { Pill, SectionTitle } from './ui';

const MAX_ITEMS = 40;

function BlockTime({ block }: { block: bigint }) {
  const client = usePublicClient();
  const { data } = useQuery({
    queryKey: ['block-ts', block.toString()],
    enabled: Boolean(client),
    staleTime: Infinity,
    queryFn: async () => Number((await client?.getBlock({ blockNumber: block }))?.timestamp ?? 0n),
  });
  return <span className="text-xs text-subtle">{data ? timeAgo(data) : `block ${block.toString()}`}</span>;
}

interface Row {
  icon: ReactNode;
  title: ReactNode;
  detail?: ReactNode;
  tone: 'ok' | 'warn' | 'bad' | 'neutral';
  tag?: string;
}

function describe(e: VaultEvent, receipts: Map<string, GatewayReceipt>, gateway: GatewayHealth | null | undefined): Row | null {
  const a = e.args;
  const key = a.key ? shortAddr(a.key as string) : '';
  switch (e.name) {
    case 'Spent': {
      const api = receipts.get(String(a.requestId))?.api ?? (gateway && String(a.payee).toLowerCase() === gateway.payee.toLowerCase() ? 'gateway' : undefined);
      return {
        icon: <Zap className="h-4 w-4 text-accent" aria-hidden />,
        title: <>Agent <span className="mono">{key}</span> paid <span className="num">{fmtUsdc(a.amount as bigint)}</span> USDC to <span className="mono">{shortAddr(a.payee as string)}</span></>,
        detail: a.viaVoucher ? 'Batched voucher settlement' : 'Direct onchain spend',
        tone: 'ok',
        tag: api,
      };
    }
    case 'SpendRejected':
      return { icon: <ShieldAlert className="h-4 w-4 text-warn" aria-hidden />, title: <>Spend rejected for <span className="mono">{key}</span></>, detail: reasonName(Number(a.reason)), tone: 'warn' };
    case 'CircuitBreakerTripped':
      return { icon: <OctagonX className="h-4 w-4 text-danger" aria-hidden />, title: <>Circuit breaker froze <span className="mono">{key}</span></>, detail: 'Repeated identical request', tone: 'bad' };
    case 'SessionCreated':
      return { icon: <Zap className="h-4 w-4 text-success" aria-hidden />, title: <>Agent key <span className="mono">{key}</span> created</>, tone: 'neutral' };
    case 'SessionRevoked':
      return { icon: <OctagonX className="h-4 w-4 text-danger" aria-hidden />, title: <>Agent key <span className="mono">{key}</span> revoked</>, tone: 'bad' };
    case 'SessionReinstated':
      return { icon: <Zap className="h-4 w-4 text-success" aria-hidden />, title: <>Agent key <span className="mono">{key}</span> reinstated</>, tone: 'neutral' };
    case 'Frozen':
      return { icon: <ShieldAlert className="h-4 w-4 text-danger" aria-hidden />, title: 'All agents frozen', tone: 'bad' };
    case 'Unfrozen':
      return { icon: <ShieldAlert className="h-4 w-4 text-success" aria-hidden />, title: 'Agents unfrozen', tone: 'neutral' };
    case 'Deposited':
      return { icon: <ArrowDownToLine className="h-4 w-4 text-success" aria-hidden />, title: <>Deposited <span className="num">{fmtUsdc(a.amount as bigint)}</span> USDC</>, tone: 'neutral' };
    case 'Withdrawn':
      return { icon: <ArrowUpFromLine className="h-4 w-4 text-muted" aria-hidden />, title: <>Withdrew <span className="num">{fmtUsdc(a.amount as bigint)}</span> USDC</>, tone: 'neutral' };
    default:
      return null;
  }
}

interface Props {
  events: VaultEvent[];
  status: ScanStatus;
  receipts: GatewayReceipt[];
  gateway: GatewayHealth | null | undefined;
}

export function ActivityFeed({ events, status, receipts, gateway }: Props) {
  const byRequest = useMemo(() => new Map(receipts.map((r) => [r.requestId, r])), [receipts]);
  const pending = receipts.filter((r) => r.status === 'pending');
  const rows = useMemo(
    () =>
      [...events]
        .sort((a, b) => (a.blockNumber === b.blockNumber ? b.logIndex - a.logIndex : a.blockNumber < b.blockNumber ? 1 : -1))
        .map((e) => ({ e, row: describe(e, byRequest, gateway) }))
        .filter((x): x is { e: VaultEvent; row: Row } => x.row !== null)
        .slice(0, MAX_ITEMS),
    [events, byRequest, gateway],
  );

  const remaining = status.head > status.scanned ? status.head - status.scanned : 0n;

  return (
    <section className="card p-6" aria-label="Live activity">
      <SectionTitle action={<Pill tone={status.error ? 'bad' : status.loading ? 'warn' : 'ok'}>{status.error ? 'Scan error' : status.loading ? 'Syncing' : 'Live'}</Pill>}>
        Activity
      </SectionTitle>
      <p className="mb-4 text-xs text-subtle">
        Scanned to block <span className="num">{status.scanned.toString()}</span> of <span className="num">{status.head.toString()}</span>
        {remaining > 0n && <> ({remaining.toString()} blocks behind)</>}. Labels come from the gateway when it is online.
      </p>

      {pending.length > 0 && (
        <p className="inner mb-3 px-3 py-2 text-xs text-muted">
          {pending.length} paid call{pending.length === 1 ? '' : 's'} waiting for the next batch settlement.
        </p>
      )}

      {rows.length === 0 ? (
        <p className="text-sm text-muted">{status.loading ? 'Reading vault events…' : 'No activity yet. Deposit USDC and create an agent key to get started.'}</p>
      ) : (
        <ul className="space-y-2">
          {rows.map(({ e, row }) => (
            <li key={`${e.txHash}-${e.logIndex}`} className="inner flex items-start gap-3 px-3 py-2.5">
              <span className="mt-0.5">{row.icon}</span>
              <div className="min-w-0 flex-1">
                <p className="text-sm text-ink-2">{row.title}</p>
                <div className="mt-0.5 flex flex-wrap items-center gap-2">
                  {row.tag && <Pill tone="neutral">{row.tag}</Pill>}
                  {row.detail && <span className={`text-xs ${row.tone === 'warn' ? 'text-warn' : 'text-subtle'}`}>{row.detail}</span>}
                  <BlockTime block={e.blockNumber} />
                </div>
              </div>
              <a className="flex min-h-11 min-w-11 items-center justify-center text-subtle hover:text-accent" href={`${ARC_TESTNET_EXPLORER}/tx/${e.txHash}`} target="_blank" rel="noopener noreferrer" aria-label="View transaction">
                <ExternalLink className="h-4 w-4" aria-hidden />
              </a>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

