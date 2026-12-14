import { ConnectKitButton } from 'connectkit';
import { Gauge } from 'lucide-react';
import type { GatewayHealth } from '@/hooks/useGateway';
import { Pill } from './ui';

export function Header({ gateway }: { gateway: GatewayHealth | null | undefined }) {
  return (
    <header className="mx-auto flex max-w-6xl flex-wrap items-center justify-between gap-3 px-4 py-5">
      <div className="flex items-center gap-3">
        <span className="flex h-10 w-10 items-center justify-center rounded-xl bg-accent text-[#0d1b2f]">
          <Gauge className="h-5 w-5" aria-hidden />
        </span>
        <div>
          <p className="display text-xl font-semibold leading-none">FlowCap</p>
          <p className="mt-1 text-xs text-subtle">Spending control for AI agents · Arc Testnet</p>
        </div>
      </div>
      <div className="flex items-center gap-3">
        {gateway === undefined ? null : gateway ? (
          <Pill tone="ok">Gateway online{gateway.mock ? ' (mock providers)' : ''}</Pill>
        ) : (
          <Pill tone="neutral">Gateway offline</Pill>
        )}
        {gateway?.telegram && <Pill tone="ok">Telegram alerts on</Pill>}
        <ConnectKitButton />
      </div>
    </header>
  );
}
