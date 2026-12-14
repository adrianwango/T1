import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import type { Address, Hex } from 'viem';

export interface QueuedVoucher {
  owner: Address;
  sessionKey: Address;
  payee: Address;
  amount: string;
  requestId: Hex;
  deadline: string;
  payloadHash: Hex;
  signature: Hex;
  queuedAt: number;
  routeId: string;
}

export interface Receipt {
  requestId: Hex;
  owner: Address;
  sessionKey: Address;
  api: string;
  amount: string;
  at: number;
  status: 'pending' | 'settled' | 'rejected' | 'expired';
  reason?: string;
  txHash?: Hex;
}

interface State {
  queue: QueuedVoucher[];
  receipts: Receipt[];
  seen: Hex[];
}

const MAX_RECEIPTS = 2000;
const MAX_SEEN = 20000;

/** Tiny JSON-file ledger so queued vouchers and receipts survive a restart. */
export class Ledger {
  private state: State = { queue: [], receipts: [], seen: [] };
  private seenSet = new Set<string>();
  private dirty = false;
  private readonly file: string;

  constructor(dir: string) {
    mkdirSync(dir, { recursive: true });
    this.file = `${dir}state.json`;
    if (existsSync(this.file)) {
      try {
        this.state = JSON.parse(readFileSync(this.file, 'utf8')) as State;
      } catch {
        // Corrupt file: start clean rather than crash the gateway.
      }
    }
    for (const id of this.state.seen) this.seenSet.add(id);
    setInterval(() => this.flush(), 2000).unref();
  }

  get queue(): QueuedVoucher[] {
    return this.state.queue;
  }

  hasSeen(requestId: Hex, owner: Address, key: Address): boolean {
    return this.seenSet.has(`${owner}:${key}:${requestId}`.toLowerCase());
  }

  enqueue(voucher: QueuedVoucher, receipt: Receipt): void {
    const id = `${voucher.owner}:${voucher.sessionKey}:${voucher.requestId}`.toLowerCase();
    this.seenSet.add(id);
    this.state.seen.push(id as Hex);
    if (this.state.seen.length > MAX_SEEN) this.state.seen.splice(0, this.state.seen.length - MAX_SEEN);
    this.state.queue.push(voucher);
    this.state.receipts.push(receipt);
    if (this.state.receipts.length > MAX_RECEIPTS) this.state.receipts.splice(0, this.state.receipts.length - MAX_RECEIPTS);
    this.dirty = true;
  }

  removeFromQueue(requestIds: Set<string>): void {
    this.state.queue = this.state.queue.filter((v) => !requestIds.has(v.requestId));
    this.dirty = true;
  }

  updateReceipt(requestId: Hex, patch: Partial<Receipt>): void {
    const r = this.state.receipts.find((x) => x.requestId === requestId);
    if (r) Object.assign(r, patch);
    this.dirty = true;
  }

  receiptsFor(owner?: string, limit = 200): Receipt[] {
    const all = owner ? this.state.receipts.filter((r) => r.owner.toLowerCase() === owner.toLowerCase()) : this.state.receipts;
    return all.slice(-limit).reverse();
  }

  /** Sum and count of not yet settled vouchers for one session key. */
  pendingFor(owner: Address, key: Address): { amount: bigint; count: bigint } {
    let amount = 0n;
    let count = 0n;
    for (const v of this.state.queue) {
      if (v.owner.toLowerCase() === owner.toLowerCase() && v.sessionKey.toLowerCase() === key.toLowerCase()) {
        amount += BigInt(v.amount);
        count += 1n;
      }
    }
    return { amount, count };
  }

  flush(): void {
    if (!this.dirty) return;
    this.dirty = false;
    const tmp = `${this.file}.tmp`;
    writeFileSync(tmp, JSON.stringify(this.state));
    renameSync(tmp, this.file);
  }
}
