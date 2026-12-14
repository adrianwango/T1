import { motion } from 'framer-motion';
import { ArrowDownToLine, ArrowUpFromLine, ExternalLink, ShieldAlert, ShieldCheck } from 'lucide-react';
import { useState } from 'react';
import { type Address, erc20Abi, isAddress } from 'viem';
import { TokenUSDC } from '@web3icons/react';
import { ARC_TESTNET_EXPLORER, ARC_USDC_ADDRESS, flowCapVaultAbi } from '@flowcap/sdk';
import { useTx } from '@/hooks/useTx';
import { VAULT_ADDRESS } from '@/lib/env';
import { fmtUsdc, parseUsdc, shortAddr } from '@/lib/format';
import { Button, Field, Pill } from './ui';

interface Props {
  owner: Address;
  vaultBalance: bigint;
  walletUsdc: bigint;
  allowance: bigint;
  frozen: boolean;
  guardian?: Address;
  onChanged: () => void;
}

type Sheet = null | 'deposit' | 'withdraw' | 'guardian';
const ZERO = '0x0000000000000000000000000000000000000000';

export function VaultCard({ owner, vaultBalance, walletUsdc, allowance, frozen, guardian, onChanged }: Props) {
  const [sheet, setSheet] = useState<Sheet>(null);
  const [amount, setAmount] = useState('');
  const [guardianInput, setGuardianInput] = useState('');
  const tx = useTx();

  const parsed = parseUsdc(amount);
  const max = sheet === 'withdraw' ? vaultBalance : walletUsdc;
  const amountError = amount && (parsed === null || parsed === 0n ? 'Enter an amount up to 6 decimals.' : parsed > max ? 'Amount exceeds your balance.' : null);

  async function submitAmount() {
    if (!parsed || parsed === 0n || amountError) return;
    if (sheet === 'deposit') {
      if (allowance < parsed) {
        const approved = await tx.run({ address: ARC_USDC_ADDRESS, abi: erc20Abi, functionName: 'approve', args: [VAULT_ADDRESS, parsed] }, 'USDC approval');
        if (!approved) return;
      }
      const ok = await tx.run({ address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'deposit', args: [parsed] }, 'Deposit');
      if (ok) done();
    } else if (sheet === 'withdraw') {
      const ok = await tx.run({ address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'withdraw', args: [parsed, owner] }, 'Withdrawal');
      if (ok) done();
    }
  }

  function done() {
    setSheet(null);
    setAmount('');
    onChanged();
  }

  async function toggleFreeze() {
    const req = frozen
      ? { address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'unfreeze' }
      : { address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'freeze', args: [owner] };
    if (await tx.run(req, frozen ? 'Unfreeze' : 'Freeze all agents')) onChanged();
  }

  async function saveGuardian() {
    const value = guardianInput.trim() === '' ? ZERO : guardianInput.trim();
    if (!isAddress(value)) return;
    const ok = await tx.run({ address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'setGuardian', args: [value] }, 'Guardian update');
    if (ok) {
      setSheet(null);
      setGuardianInput('');
      onChanged();
    }
  }

  const label = tx.phase === 'wallet' ? 'Confirm in wallet…' : tx.phase === 'confirming' ? 'Confirming…' : null;
  const needsApproval = sheet === 'deposit' && parsed !== null && allowance < parsed;

  return (
    <section className="card p-6" aria-label="Vault balance">
      <div className="flex items-center justify-between">
        <span className="text-[11px] font-semibold uppercase tracking-[0.08em] text-subtle">Vault balance</span>
        {frozen ? <Pill tone="bad">All agents frozen</Pill> : <Pill tone="ok">Active</Pill>}
      </div>

      <div className="mt-3 flex items-center gap-3">
        <TokenUSDC variant="branded" size={36} />
        <motion.div key={vaultBalance.toString()} initial={{ opacity: 0.4, y: 4 }} animate={{ opacity: 1, y: 0 }} className="display num text-5xl font-semibold">
          {fmtUsdc(vaultBalance)}
        </motion.div>
        <span className="text-sm text-subtle">USDC</span>
      </div>
      <p className="mt-2 text-sm text-muted">
        Your wallet holds <span className="num text-ink-2">{fmtUsdc(walletUsdc)}</span> USDC. Agents only spend what you move into the vault.
      </p>

      <div className="mt-5 grid grid-cols-2 gap-3">
        <Button onClick={() => { setSheet('deposit'); setAmount(''); }}>
          <ArrowDownToLine className="h-4 w-4" aria-hidden /> Deposit
        </Button>
        <Button variant="ghost" onClick={() => { setSheet('withdraw'); setAmount(''); }} disabled={vaultBalance === 0n}>
          <ArrowUpFromLine className="h-4 w-4" aria-hidden /> Withdraw
        </Button>
      </div>

      {sheet === 'deposit' || sheet === 'withdraw' ? (
        <div className="inner mt-4 space-y-3 p-4">
          <Field
            label={sheet === 'deposit' ? 'Deposit amount' : 'Withdraw amount'}
            inputMode="decimal"
            placeholder="0.00"
            value={amount}
            onChange={(e) => setAmount(e.target.value)}
            suffix="USDC"
            hint={amountError ?? `Available: ${fmtUsdc(max)} USDC`}
          />
          <div className="flex gap-2">
            <Button variant="ghost" className="flex-1" onClick={() => setAmount(fmtUsdc(max, 6).replace(/,/g, ''))}>Max</Button>
            <Button className="flex-[2]" loading={tx.busy} disabled={!parsed || Boolean(amountError)} onClick={submitAmount}>
              {label ?? (needsApproval ? 'Approve and deposit' : sheet === 'deposit' ? 'Deposit' : 'Withdraw')}
            </Button>
          </div>
          <Button variant="ghost" className="w-full" onClick={() => setSheet(null)}>Cancel</Button>
        </div>
      ) : null}

      <div className="mt-6 border-t border-white/10 pt-5">
        <div className="flex items-start gap-3">
          {frozen ? <ShieldAlert className="mt-0.5 h-5 w-5 text-danger" aria-hidden /> : <ShieldCheck className="mt-0.5 h-5 w-5 text-success" aria-hidden />}
          <div className="flex-1">
            <p className="text-sm font-semibold text-ink">Emergency stop</p>
            <p className="text-xs text-muted">Freezing blocks every agent at once. Withdrawals keep working. The same call is available from the CLI.</p>
          </div>
        </div>
        <Button variant={frozen ? 'ghost' : 'danger'} className="mt-3 w-full" loading={tx.busy && !sheet} onClick={toggleFreeze}>
          {frozen ? 'Unfreeze agents' : 'Freeze all agents'}
        </Button>

        <div className="mt-4 flex items-center justify-between text-xs text-subtle">
          <span>Guardian: <span className="mono text-muted">{guardian && guardian !== ZERO ? shortAddr(guardian) : 'none'}</span></span>
          <button className="min-h-11 text-accent hover:text-accent-hover" onClick={() => setSheet(sheet === 'guardian' ? null : 'guardian')}>
            {sheet === 'guardian' ? 'Close' : 'Change'}
          </button>
        </div>
        {sheet === 'guardian' && (
          <div className="inner mt-1 space-y-3 p-4">
            <Field
              label="Guardian address"
              placeholder="0x… (leave empty to remove)"
              value={guardianInput}
              onChange={(e) => setGuardianInput(e.target.value)}
              hint="A guardian can freeze and revoke keys, never withdraw or change rules. Use a hot wallet or alert bot."
            />
            <Button className="w-full" loading={tx.busy} disabled={guardianInput.trim() !== '' && !isAddress(guardianInput.trim())} onClick={saveGuardian}>
              Save guardian
            </Button>
          </div>
        )}
      </div>

      <a className="mt-4 inline-flex min-h-11 items-center gap-1.5 text-xs text-subtle hover:text-accent" href={`${ARC_TESTNET_EXPLORER}/address/${VAULT_ADDRESS}`} target="_blank" rel="noopener noreferrer">
        Vault contract <span className="mono">{shortAddr(VAULT_ADDRESS)}</span> <ExternalLink className="h-3 w-3" aria-hidden />
      </a>
    </section>
  );
}
