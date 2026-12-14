import { Check, Copy, KeyRound } from 'lucide-react';
import { useState } from 'react';
import { toast } from 'sonner';
import type { Address, Hex } from 'viem';
import { generatePrivateKey, privateKeyToAccount } from 'viem/accounts';
import { flowCapVaultAbi } from '@flowcap/sdk';
import { useTx } from '@/hooks/useTx';
import { VAULT_ADDRESS } from '@/lib/env';
import { parseUsdc } from '@/lib/format';
import { Button, Field } from './ui';

const MODES = [
  { id: 0, name: 'Strict', desc: 'Only payees you whitelist.' },
  { id: 1, name: 'Registry', desc: 'Whitelist, or payees scoring at or above your threshold.' },
  { id: 2, name: 'Micro-sandbox', desc: 'Unknown payees allowed within a small daily sandbox budget.' },
] as const;

interface Props {
  owner: Address;
  registrySet: boolean;
  onCreated: () => void;
  onClose: () => void;
}

interface Created {
  key: Hex;
  address: Address;
}

/** Defaults follow the FlowCap spec: $0.25 per call, $10 per day, $1 per 10 minutes. */
export function CreateAgentForm({ owner, registrySet, onCreated, onClose }: Props) {
  const [mode, setMode] = useState<0 | 1 | 2>(0);
  const [maxPerTx, setMaxPerTx] = useState('0.25');
  const [dailyCap, setDailyCap] = useState('10');
  const [velocityCap, setVelocityCap] = useState('1');
  const [velocityMinutes, setVelocityMinutes] = useState('10');
  const [velocityMaxTx, setVelocityMaxTx] = useState('50');
  const [repeatLimit, setRepeatLimit] = useState('5');
  const [sandboxCap, setSandboxCap] = useState('0.5');
  const [minScore, setMinScore] = useState('50');
  const [expiryDays, setExpiryDays] = useState('30');
  const [created, setCreated] = useState<Created | null>(null);
  const [copied, setCopied] = useState(false);
  const tx = useTx();

  const perTx = parseUsdc(maxPerTx);
  const daily = parseUsdc(dailyCap);
  const velocity = parseUsdc(velocityCap);
  const sandbox = parseUsdc(sandboxCap);
  const minutes = Number(velocityMinutes);
  const days = Number(expiryDays);
  const maxTx = Number(velocityMaxTx);
  const repeat = Number(repeatLimit);

  let error: string | null = null;
  if (!perTx || !daily || !velocity || sandbox === null) error = 'Enter valid USDC amounts (up to 6 decimals).';
  else if (perTx > daily) error = 'Per-call cap cannot exceed the daily cap.';
  else if (velocity > daily) error = 'Velocity cap cannot exceed the daily cap.';
  else if (sandbox > daily) error = 'Sandbox budget cannot exceed the daily cap.';
  else if (!Number.isInteger(minutes) || minutes < 1 || minutes > 60) error = 'Velocity window must be 1 to 60 whole minutes.';
  else if (!Number.isInteger(maxTx) || maxTx < 1 || maxTx > 65535) error = 'Max calls per window must be a positive whole number.';
  else if (!Number.isInteger(repeat) || repeat < 0 || repeat > 255) error = 'Repeat limit must be 0 (off) to 255.';
  else if (!Number.isInteger(days) || days < 1 || days > 365) error = 'Key lifetime must be 1 to 365 days.';
  else if (mode === 1 && !registrySet) error = 'Registry mode needs a reputation registry. Set one in the Payees panel first.';

  async function create() {
    if (error || !perTx || !daily || !velocity || sandbox === null) return;
    // The private key lives only in this browser tab. Only its address goes onchain.
    const key = generatePrivateKey();
    const address = privateKeyToAccount(key).address;
    const policy = {
      maxPerTx: perTx,
      dailyCap: daily,
      velocityCap: velocity,
      velocityWindow: minutes * 60,
      velocityMaxTx: maxTx,
      repeatLimit: repeat,
      mode,
      sandboxDailyCap: mode === 2 ? sandbox : 0n,
      registryMinScore: BigInt(Math.max(0, Math.floor(Number(minScore) || 0))),
      expiry: BigInt(Math.floor(Date.now() / 1000) + days * 86400),
    };
    const ok = await tx.run({ address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'createSession', args: [address, policy] }, 'Agent key');
    if (ok) {
      setCreated({ key, address });
      onCreated();
    }
  }

  if (created) {
    const snippet = `FLOWCAP_SESSION_KEY=${created.key}\nFLOWCAP_OWNER=${owner}\nFLOWCAP_VAULT=${VAULT_ADDRESS}`;
    return (
      <div className="inner space-y-3 p-5">
        <p className="text-sm font-semibold text-success">
          <Check className="mr-1 inline h-4 w-4" aria-hidden />
          Agent key registered onchain
        </p>
        <div className="rounded-xl border border-warn/40 bg-warn/10 p-3">
          <p className="mb-2 text-xs font-semibold text-warn">Save this now. FlowCap never stores the private key and cannot show it again.</p>
          <pre className="mono overflow-x-auto whitespace-pre-wrap break-all text-[11px] text-ink-2">{snippet}</pre>
          <Button
            variant="ghost"
            className="mt-2 w-full"
            onClick={async () => {
              await navigator.clipboard.writeText(snippet);
              setCopied(true);
              toast.success('Copied to clipboard.');
            }}
          >
            <Copy className="h-4 w-4" aria-hidden /> {copied ? 'Copied' : 'Copy to clipboard'}
          </Button>
        </div>
        <Button className="w-full" disabled={!copied} onClick={onClose}>
          {copied ? 'I saved it, close' : 'Copy the key to continue'}
        </Button>
      </div>
    );
  }

  return (
    <div className="inner space-y-4 p-5">
      <fieldset className="space-y-2" disabled={tx.busy}>
        <legend className="mb-1.5 text-[11px] font-semibold uppercase tracking-[0.08em] text-subtle">Who can this agent pay</legend>
        <div className="grid gap-2 sm:grid-cols-3">
          {MODES.map((m) => (
            <button
              key={m.id}
              type="button"
              onClick={() => setMode(m.id)}
              aria-pressed={mode === m.id}
              className={`min-h-11 rounded-xl border p-3 text-left transition-colors ${mode === m.id ? 'border-accent bg-accent/10' : 'border-white/10 hover:bg-white/5'}`}
            >
              <span className="block text-sm font-semibold text-ink">{m.name}</span>
              <span className="mt-0.5 block text-xs text-muted">{m.desc}</span>
            </button>
          ))}
        </div>
      </fieldset>

      <div className="grid grid-cols-2 gap-3">
        <Field label="Max per call" suffix="USDC" inputMode="decimal" value={maxPerTx} onChange={(e) => setMaxPerTx(e.target.value)} />
        <Field label="Daily cap (rolling 24h)" suffix="USDC" inputMode="decimal" value={dailyCap} onChange={(e) => setDailyCap(e.target.value)} />
        <Field label="Velocity cap" suffix="USDC" inputMode="decimal" value={velocityCap} onChange={(e) => setVelocityCap(e.target.value)} />
        <Field label="Velocity window" suffix="min" inputMode="numeric" value={velocityMinutes} onChange={(e) => setVelocityMinutes(e.target.value)} />
        <Field label="Max calls per window" inputMode="numeric" value={velocityMaxTx} onChange={(e) => setVelocityMaxTx(e.target.value)} />
        <Field label="Loop breaker" suffix="repeats" inputMode="numeric" value={repeatLimit} onChange={(e) => setRepeatLimit(e.target.value)} hint="Freeze the key when one identical request repeats this often. 0 = off." />
        {mode === 2 && <Field label="Sandbox budget / day" suffix="USDC" inputMode="decimal" value={sandboxCap} onChange={(e) => setSandboxCap(e.target.value)} />}
        {mode === 1 && <Field label="Min reputation score" inputMode="numeric" value={minScore} onChange={(e) => setMinScore(e.target.value)} />}
        <Field label="Key lifetime" suffix="days" inputMode="numeric" value={expiryDays} onChange={(e) => setExpiryDays(e.target.value)} />
      </div>

      {error && <p className="text-xs text-danger" role="alert">{error}</p>}
      <div className="flex gap-2">
        <Button variant="ghost" onClick={onClose} disabled={tx.busy}>Cancel</Button>
        <Button className="flex-1" loading={tx.busy} disabled={Boolean(error)} onClick={create}>
          <KeyRound className="h-4 w-4" aria-hidden />
          {tx.phase === 'wallet' ? 'Confirm in wallet…' : tx.phase === 'confirming' ? 'Confirming…' : 'Create agent key'}
        </Button>
      </div>
    </div>
  );
}
