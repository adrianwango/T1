import { Plus, X } from 'lucide-react';
import { useMemo, useState } from 'react';
import { type Address, isAddress } from 'viem';
import { flowCapVaultAbi } from '@flowcap/sdk';
import type { GatewayHealth } from '@/hooks/useGateway';
import { useTx } from '@/hooks/useTx';
import type { VaultEvent } from '@/hooks/useVaultEvents';
import { REGISTRY_ADDRESS, VAULT_ADDRESS } from '@/lib/env';
import { shortAddr } from '@/lib/format';
import { Button, Field, SectionTitle } from './ui';

const ZERO = '0x0000000000000000000000000000000000000000';

interface Props {
  events: VaultEvent[];
  gateway: GatewayHealth | null | undefined;
  registry?: Address;
  onChanged: () => void;
}

/** Latest allow/deny per payee, replayed from PayeeAllowed events in chain order. */
function allowedPayees(events: VaultEvent[]): Address[] {
  const state = new Map<string, boolean>();
  const ordered = events
    .filter((e) => e.name === 'PayeeAllowed')
    .sort((a, b) => (a.blockNumber === b.blockNumber ? a.logIndex - b.logIndex : a.blockNumber < b.blockNumber ? -1 : 1));
  for (const e of ordered) state.set((e.args.payee as string).toLowerCase(), Boolean(e.args.allowed));
  return ordered
    .map((e) => e.args.payee as Address)
    .filter((p, i, arr) => arr.findIndex((q) => q.toLowerCase() === p.toLowerCase()) === i)
    .filter((p) => state.get(p.toLowerCase()));
}

export function PayeesPanel({ events, gateway, registry, onChanged }: Props) {
  const [input, setInput] = useState('');
  const [registryInput, setRegistryInput] = useState(REGISTRY_ADDRESS ?? '');
  const tx = useTx();
  const payees = useMemo(() => allowedPayees(events), [events]);
  const gatewayAllowed = gateway ? payees.some((p) => p.toLowerCase() === gateway.payee.toLowerCase()) : false;
  const valid = isAddress(input.trim());
  const registryActive = registry && registry !== ZERO;

  async function setAllowed(payee: Address, allowed: boolean) {
    const ok = await tx.run({ address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'setPayeeAllowed', args: [payee, allowed] }, allowed ? 'Payee allowed' : 'Payee removed');
    if (ok) {
      setInput('');
      onChanged();
    }
  }

  async function saveRegistry() {
    const value = registryInput.trim() === '' ? ZERO : registryInput.trim();
    if (!isAddress(value)) return;
    const ok = await tx.run({ address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'setRegistry', args: [value] }, 'Registry update');
    if (ok) onChanged();
  }

  return (
    <section className="card p-6" aria-label="Payees">
      <SectionTitle>Payees</SectionTitle>

      {gateway && !gatewayAllowed && (
        <div className="inner mb-4 flex flex-wrap items-center justify-between gap-3 p-3">
          <p className="text-xs text-muted">
            The FlowCap gateway receives payments at <span className="mono text-ink-2">{shortAddr(gateway.payee)}</span>. Allow it so Strict agents can call the bundled APIs.
          </p>
          <Button loading={tx.busy} onClick={() => setAllowed(gateway.payee, true)}>Allow gateway</Button>
        </div>
      )}

      <ul className="space-y-2">
        {payees.length === 0 && <li className="text-sm text-muted">No allowed payees yet. Strict agents cannot pay anyone until you add one.</li>}
        {payees.map((p) => (
          <li key={p} className="inner flex items-center justify-between px-3 py-2">
            <span className="mono text-sm text-ink-2">
              {shortAddr(p)}
              {gateway && p.toLowerCase() === gateway.payee.toLowerCase() && <span className="ml-2 text-xs text-accent">gateway</span>}
            </span>
            <button className="flex min-h-11 min-w-11 items-center justify-center text-subtle hover:text-danger" aria-label={`Remove ${p}`} onClick={() => setAllowed(p, false)} disabled={tx.busy}>
              <X className="h-4 w-4" aria-hidden />
            </button>
          </li>
        ))}
      </ul>

      <div className="mt-4 flex items-end gap-2">
        <Field className="flex-1" label="Add payee address" placeholder="0x…" value={input} onChange={(e) => setInput(e.target.value)} />
        <Button loading={tx.busy} disabled={!valid} onClick={() => setAllowed(input.trim() as Address, true)} aria-label="Add payee">
          <Plus className="h-4 w-4" aria-hidden />
        </Button>
      </div>

      <div className="mt-6 border-t border-white/10 pt-5">
        <p className="mb-1 text-sm font-semibold text-ink">Reputation registry</p>
        <p className="mb-3 text-xs text-muted">
          Used by Registry mode. Point it to a contract that returns a score per payee (a curated registry or a Kyro adapter). Currently:{' '}
          <span className="mono text-ink-2">{registryActive ? shortAddr(registry) : 'not set'}</span>
        </p>
        <div className="flex items-end gap-2">
          <Field className="flex-1" label="Registry address" placeholder="0x… (empty to clear)" value={registryInput} onChange={(e) => setRegistryInput(e.target.value)} />
          <Button variant="ghost" loading={tx.busy} disabled={registryInput.trim() !== '' && !isAddress(registryInput.trim())} onClick={saveRegistry}>Save</Button>
        </div>
      </div>
    </section>
  );
}
