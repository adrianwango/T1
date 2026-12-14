import { ConnectKitButton } from 'connectkit';
import { KeyRound, ShieldCheck, Timer } from 'lucide-react';
import { useAccount, useSwitchChain } from 'wagmi';
import { ARC_TESTNET_CHAIN_ID } from '@flowcap/sdk';
import { ActivityFeed } from '@/components/ActivityFeed';
import { AgentsPanel } from '@/components/AgentsPanel';
import { Header } from '@/components/Header';
import { PayeesPanel } from '@/components/PayeesPanel';
import { VaultCard } from '@/components/VaultCard';
import { Button } from '@/components/ui';
import { useGatewayHealth, useGatewayReceipts } from '@/hooks/useGateway';
import { useVaultEvents } from '@/hooks/useVaultEvents';
import { sessionKeysFrom, useSessions, useVaultState } from '@/hooks/useVaultState';

const ZERO = '0x0000000000000000000000000000000000000000';

function Landing() {
  const points = [
    { icon: ShieldCheck, title: 'Caps an agent cannot break', text: 'Per call, rolling 24h and velocity limits are enforced by the vault contract, not by the agent.' },
    { icon: KeyRound, title: 'Keys that can only spend', text: 'A session key cannot withdraw, approve or change rules. Revoke it in one tap, or from the CLI.' },
    { icon: Timer, title: 'Micro payments, batched', text: 'Agents sign tiny vouchers off-chain. The gateway settles them in one transaction.' },
  ];
  return (
    <main className="mx-auto max-w-3xl px-4 py-16 text-center">
      <h1 className="display text-balance text-5xl font-semibold">Give your AI agent a budget, not your wallet.</h1>
      <p className="mx-auto mt-4 max-w-xl text-pretty text-muted">
        Deposit USDC into a vault on Arc, issue capped session keys to your agents, and stop them instantly if something looks wrong.
      </p>
      <div className="mt-8 flex justify-center">
        <ConnectKitButton label="Connect wallet" />
      </div>
      <div className="mt-14 grid gap-3 text-left sm:grid-cols-3">
        {points.map((p) => (
          <div key={p.title} className="card p-5">
            <p.icon className="h-5 w-5 text-accent" aria-hidden />
            <p className="mt-3 text-sm font-semibold">{p.title}</p>
            <p className="mt-1 text-xs text-muted">{p.text}</p>
          </div>
        ))}
      </div>
    </main>
  );
}

function Dashboard({ owner }: { owner: `0x${string}` }) {
  const vault = useVaultState(owner);
  const { events, status } = useVaultEvents(owner);
  const keys = sessionKeysFrom(events);
  const { sessions, refetch: refetchSessions } = useSessions(owner, keys);
  const gateway = useGatewayHealth();
  const receipts = useGatewayReceipts(owner);

  const refresh = () => {
    void vault.refetch();
    void refetchSessions();
    void receipts.refetch();
  };

  return (
    <main className="mx-auto grid max-w-6xl gap-4 px-4 pb-16 lg:grid-cols-[360px_1fr]">
      <div className="space-y-4 lg:sticky lg:top-4 lg:self-start">
        <VaultCard
          owner={owner}
          vaultBalance={vault.vaultBalance}
          walletUsdc={vault.walletUsdc}
          allowance={vault.allowance}
          frozen={vault.frozen}
          guardian={vault.guardian}
          onChanged={refresh}
        />
        <PayeesPanel events={events} gateway={gateway.data} registry={vault.registry} onChanged={refresh} />
      </div>
      <div className="space-y-4">
        <AgentsPanel
          owner={owner}
          sessions={sessions}
          registrySet={Boolean(vault.registry && vault.registry !== ZERO)}
          scanning={status.loading}
          onChanged={refresh}
        />
        <ActivityFeed events={events} status={status} receipts={receipts.data ?? []} gateway={gateway.data} />
      </div>
    </main>
  );
}

export default function App() {
  const { address, chainId, isConnected } = useAccount();
  const { switchChain, isPending } = useSwitchChain();
  const gateway = useGatewayHealth();
  const wrongChain = isConnected && chainId !== ARC_TESTNET_CHAIN_ID;

  return (
    <div className="min-h-dvh">
      <Header gateway={gateway.data} />
      {wrongChain && (
        <div className="mx-auto mb-4 flex max-w-6xl flex-wrap items-center justify-between gap-3 rounded-2xl border border-warn/40 bg-warn/10 px-4 py-3">
          <p className="text-sm text-warn">Your wallet is on another network. FlowCap runs on Arc Testnet.</p>
          <Button loading={isPending} onClick={() => switchChain({ chainId: ARC_TESTNET_CHAIN_ID })}>Switch to Arc Testnet</Button>
        </div>
      )}
      {address ? <Dashboard owner={address} /> : <Landing />}
    </div>
  );
}
