import { Bot, OctagonX, RotateCcw } from 'lucide-react';
import type { Address } from 'viem';
import { flowCapVaultAbi } from '@flowcap/sdk';
import { useTx } from '@/hooks/useTx';
import type { SessionView } from '@/hooks/useVaultState';
import { VAULT_ADDRESS } from '@/lib/env';
import { fmtUsdc, shortAddr } from '@/lib/format';
import { Button, Pill, UsageBar } from './ui';

const MODE_NAMES = ['Strict', 'Registry', 'Micro-sandbox'];

export function SessionCard({ owner, session, onChanged }: { owner: Address; session: SessionView; onChanged: () => void }) {
  const tx = useTx();
  const { policy: p } = session;
  const expired = Number(p.expiry) * 1000 < Date.now();
  const live = !session.revoked && !session.tripped && !expired;

  async function revoke() {
    const ok = await tx.run({ address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'revokeSession', args: [owner, session.key] }, 'Kill switch');
    if (ok) onChanged();
  }
  async function reinstate() {
    const ok = await tx.run({ address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'reinstateSession', args: [session.key] }, 'Reinstate');
    if (ok) onChanged();
  }

  return (
    <article className="inner p-4">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2">
          <Bot className="h-4 w-4 text-accent" aria-hidden />
          <span className="mono text-sm text-ink">{shortAddr(session.key)}</span>
          <Pill tone="neutral">{MODE_NAMES[p.mode] ?? 'Unknown'}</Pill>
        </div>
        {session.revoked ? <Pill tone="bad">Revoked</Pill> : session.tripped ? <Pill tone="bad">Breaker tripped</Pill> : expired ? <Pill tone="warn">Expired</Pill> : <Pill tone="ok">Live</Pill>}
      </div>

      <div className="mt-4 space-y-3">
        <UsageBar label="Rolling 24h" used={session.dailyUsed} cap={p.dailyCap} format={fmtUsdc} />
        <UsageBar label={`Velocity (${p.velocityWindow / 60} min)`} used={session.velocityUsed} cap={p.velocityCap} format={fmtUsdc} />
        {p.mode === 2 && <UsageBar label="Sandbox (24h)" used={session.sandboxUsed} cap={p.sandboxDailyCap} format={fmtUsdc} />}
      </div>

      <dl className="mt-4 grid grid-cols-3 gap-2 text-xs">
        <div><dt className="text-subtle">Per call</dt><dd className="num text-ink-2">{fmtUsdc(p.maxPerTx)}</dd></div>
        <div><dt className="text-subtle">Calls in window</dt><dd className="num text-ink-2">{session.velocityTxUsed.toString()} / {p.velocityMaxTx}</dd></div>
        <div><dt className="text-subtle">Total spent</dt><dd className="num text-ink-2">{fmtUsdc(session.totalSpent)}</dd></div>
      </dl>

      <div className="mt-4 flex gap-2">
        {session.tripped && !session.revoked && (
          <Button variant="ghost" className="flex-1" loading={tx.busy} onClick={reinstate}>
            <RotateCcw className="h-4 w-4" aria-hidden /> Reinstate
          </Button>
        )}
        {!session.revoked && (
          <Button variant="danger" className="flex-1" loading={tx.busy} onClick={revoke} disabled={!live && !session.tripped}>
            <OctagonX className="h-4 w-4" aria-hidden /> Kill switch
          </Button>
        )}
      </div>
    </article>
  );
}
