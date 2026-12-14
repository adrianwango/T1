import { type PublicClient, type WalletClient, parseEventLogs } from 'viem';
import { flowCapVaultAbi } from '../sdk/src/abi';
import { reasonName } from '../sdk/src/constants';
import type { Alerts } from './alerts';
import type { GatewayConfig } from './config';
import type { Ledger, QueuedVoucher } from './ledger';

const MAX_BATCH = 50;
/** Flush early when a queued voucher is this close to its deadline (it could not be settled afterwards). */
const DEADLINE_MARGIN_MS = 30_000;

/**
 * Micro payments ($0.005) are not worth one transaction each. Vouchers are signed off-chain by the
 * agent, queued here, and settled in one `settleVouchers` transaction when the batch passes a
 * USDC threshold, an age limit, or is about to expire.
 */
export class Settler {
  private busy = false;
  private timer?: ReturnType<typeof setInterval>;

  constructor(
    private readonly cfg: GatewayConfig,
    private readonly ledger: Ledger,
    private readonly alerts: Alerts,
    private readonly pub: PublicClient,
    private readonly wallet: WalletClient,
  ) {}

  start(): void {
    this.timer = setInterval(() => void this.tick(), 5000);
    this.timer.unref();
  }

  stop(): void {
    if (this.timer) clearInterval(this.timer);
  }

  private isDue(queue: QueuedVoucher[], now: number): boolean {
    if (queue.length === 0) return false;
    const total = queue.reduce((s, v) => s + BigInt(v.amount), 0n);
    if (total >= this.cfg.settleThreshold) return true;
    if (queue.length >= MAX_BATCH) return true;
    const oldest = Math.min(...queue.map((v) => v.queuedAt));
    if (now - oldest >= this.cfg.settleMaxAgeMs) return true;
    const earliestDeadline = Math.min(...queue.map((v) => Number(v.deadline) * 1000));
    return earliestDeadline - now < DEADLINE_MARGIN_MS;
  }

  /** Settle now regardless of thresholds (used on shutdown and by the /v1/settle admin hook). */
  async flushNow(): Promise<void> {
    await this.run(true);
  }

  async tick(): Promise<void> {
    await this.run(false);
  }

  private async run(force: boolean): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      const now = Date.now();
      // Drop vouchers whose deadline passed: the vault would reject them anyway.
      const expired = this.ledger.queue.filter((v) => Number(v.deadline) * 1000 <= now + 2000);
      for (const v of expired) this.ledger.updateReceipt(v.requestId, { status: 'expired', reason: 'DEADLINE' });
      if (expired.length) this.ledger.removeFromQueue(new Set(expired.map((v) => v.requestId)));

      const queue = this.ledger.queue;
      if (!(force ? queue.length > 0 : this.isDue(queue, now))) return;
      await this.settleBatch(queue.slice(0, MAX_BATCH));
    } catch (err) {
      console.warn('settlement failed, will retry:', err instanceof Error ? err.message.slice(0, 200) : 'unknown');
    } finally {
      this.busy = false;
    }
  }

  private async settleBatch(batch: QueuedVoucher[]): Promise<void> {
    const vouchers = batch.map((v) => ({
      owner: v.owner,
      sessionKey: v.sessionKey,
      payee: v.payee,
      amount: BigInt(v.amount),
      requestId: v.requestId,
      deadline: BigInt(v.deadline),
      payloadHash: v.payloadHash,
    }));
    const hash = await this.wallet.writeContract({
      account: this.cfg.relayer,
      chain: this.wallet.chain,
      address: this.cfg.vault,
      abi: flowCapVaultAbi,
      functionName: 'settleVouchers',
      args: [vouchers, batch.map((v) => v.signature)],
    });
    const receipt = await this.pub.waitForTransactionReceipt({ hash });
    if (receipt.status !== 'success') throw new Error(`settleVouchers reverted in ${hash}`);

    const logs = parseEventLogs({
      abi: flowCapVaultAbi,
      logs: receipt.logs,
      eventName: ['Spent', 'SpendRejected', 'CircuitBreakerTripped'],
    });
    const handled = new Set<string>();
    for (const log of logs) {
      if (log.eventName === 'Spent') {
        this.ledger.updateReceipt(log.args.requestId, { status: 'settled', txHash: hash });
        handled.add(log.args.requestId);
      } else if (log.eventName === 'SpendRejected') {
        const reason = reasonName(Number(log.args.reason));
        this.ledger.updateReceipt(log.args.requestId, { status: 'rejected', reason, txHash: hash });
        handled.add(log.args.requestId);
        void this.alerts.send(`FlowCap: spend rejected (${reason}) for agent key ${log.args.key}.`);
      } else if (log.eventName === 'CircuitBreakerTripped') {
        void this.alerts.send(`FlowCap: circuit breaker tripped for agent key ${log.args.key}. The key is frozen until the owner reinstates it.`);
      }
    }
    // Anything not mentioned in logs was fully processed; clear the batch either way.
    this.ledger.removeFromQueue(new Set(batch.map((v) => v.requestId)));
    for (const v of batch) {
      if (!handled.has(v.requestId)) this.ledger.updateReceipt(v.requestId, { status: 'rejected', reason: 'UNKNOWN', txHash: hash });
    }
  }
}
