import {
  type Address,
  type Hex,
  type PublicClient,
  createPublicClient,
  createWalletClient,
  http,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { flowCapVaultAbi } from './abi';
import { ARC_TESTNET_CHAIN_ID, ARC_TESTNET_RPC_URL, arcTestnet, reasonName } from './constants';
import {
  type PaymentRequired,
  type PaymentRequirement,
  type Voucher,
  encodePayment,
  hashRequest,
  randomRequestId,
  signVoucher,
} from './voucher';

export interface FlowCapAgentConfig {
  /** Session key private key. Only authorises vault spends within the owner's policy. */
  sessionKey: Hex;
  /** Wallet that owns the vault balance the session key spends from. */
  owner: Address;
  vault: Address;
  chainId?: number;
  rpcUrl?: string;
  /** Client-side safety net, USDC atomic units. Refuses any single price above it. Default $0.25. */
  maxPricePerCall?: bigint;
  /** Voucher lifetime in seconds (default 300). The gateway wants 60 to 3600; the vault rejects anything above 3600. */
  voucherTtlSeconds?: number;
  fetch?: typeof globalThis.fetch;
  onPayment?: (event: PaymentEvent) => void;
}

export interface PaymentEvent {
  url: string;
  amount: bigint;
  payee: Address;
  requestId: Hex;
}

export class FlowCapPaymentError extends Error {
  constructor(message: string, readonly status?: number, readonly detail?: unknown) {
    super(message);
    this.name = 'FlowCapPaymentError';
  }
}

export interface Usage {
  dailyUsed: bigint;
  velocityUsed: bigint;
  velocityTxUsed: bigint;
  sandboxUsed: bigint;
  totalSpent: bigint;
  tripped: boolean;
  revoked: boolean;
  expiry: bigint;
}

/**
 * Agent-side client. Wrap any HTTP call with `agent.fetch(...)`: on an HTTP 402 it signs an
 * off-chain voucher with the session key and retries. No gas is needed for vouchers.
 */
export class FlowCapAgent {
  readonly account;
  readonly chainId: number;
  private readonly cfg: Required<Pick<FlowCapAgentConfig, 'maxPricePerCall' | 'voucherTtlSeconds'>> &
    FlowCapAgentConfig;
  private readonly fetchImpl: typeof globalThis.fetch;
  private publicClient?: PublicClient;

  constructor(config: FlowCapAgentConfig) {
    this.cfg = { maxPricePerCall: 250_000n, voucherTtlSeconds: 300, ...config };
    this.chainId = config.chainId ?? ARC_TESTNET_CHAIN_ID;
    this.account = privateKeyToAccount(config.sessionKey);
    this.fetchImpl = config.fetch ?? globalThis.fetch.bind(globalThis);
  }

  get address(): Address {
    return this.account.address;
  }

  private get client(): PublicClient {
    this.publicClient ??= createPublicClient({
      chain: arcTestnet,
      transport: http(this.cfg.rpcUrl ?? ARC_TESTNET_RPC_URL),
    }) as PublicClient;
    return this.publicClient;
  }

  /** Drop-in replacement for `fetch` that pays 402 challenges from the vault. */
  async fetch(input: string | URL, init: RequestInit = {}): Promise<Response> {
    const url = new URL(input.toString());
    const method = (init.method ?? 'GET').toUpperCase();
    const body = typeof init.body === 'string' ? init.body : init.body == null ? '' : null;
    if (body === null) throw new FlowCapPaymentError('FlowCap requires a string or empty request body');

    const first = await this.fetchImpl(url, init);
    if (first.status !== 402) return first;

    const challenge = (await first.json().catch(() => null)) as PaymentRequired | null;
    const requirement = challenge?.accepts?.find(
      (a) => a.scheme === 'flowcap-voucher' && a.chainId === this.chainId,
    );
    if (!requirement) throw new FlowCapPaymentError('No supported payment option in 402 response', 402, challenge);

    const header = await this.pay(requirement, method, url, body);
    const headers = new Headers(init.headers);
    headers.set('X-PAYMENT', header);
    return this.fetchImpl(url, { ...init, headers });
  }

  /** Builds the signed `X-PAYMENT` header for one requirement. Exposed for custom transports. */
  async pay(requirement: PaymentRequirement, method: string, url: URL, body: string): Promise<string> {
    const amount = BigInt(requirement.maxAmountRequired);
    if (amount > this.cfg.maxPricePerCall) {
      throw new FlowCapPaymentError(
        `Price ${amount} exceeds client cap ${this.cfg.maxPricePerCall} (USDC atomic units)`,
      );
    }
    if (requirement.extra.vault.toLowerCase() !== this.cfg.vault.toLowerCase()) {
      throw new FlowCapPaymentError('Gateway asked to pay a different vault than configured');
    }
    const voucher: Voucher = {
      owner: this.cfg.owner,
      sessionKey: this.account.address,
      payee: requirement.payTo,
      amount,
      requestId: randomRequestId(),
      deadline: BigInt(Math.floor(Date.now() / 1000) + this.cfg.voucherTtlSeconds),
      payloadHash: hashRequest(method, url.pathname + url.search, body),
    };
    const signature = await signVoucher(this.account, { chainId: this.chainId, vault: this.cfg.vault }, voucher);
    this.cfg.onPayment?.({ url: url.toString(), amount, payee: voucher.payee, requestId: voucher.requestId });
    return encodePayment(voucher, signature);
  }

  /**
   * Direct onchain spend for larger payments (the vault enforces a minimum, $0.10 by default).
   * The session key pays gas, so it must hold a little USDC on Arc.
   */
  async payDirect(payee: Address, amount: bigint, payloadHash: Hex): Promise<Hex> {
    const wallet = createWalletClient({
      account: this.account,
      chain: arcTestnet,
      transport: http(this.cfg.rpcUrl ?? ARC_TESTNET_RPC_URL),
    });
    const deadline = BigInt(Math.floor(Date.now() / 1000) + this.cfg.voucherTtlSeconds);
    return wallet.writeContract({
      address: this.cfg.vault,
      abi: flowCapVaultAbi,
      functionName: 'spend',
      args: [this.cfg.owner, payee, amount, randomRequestId(), payloadHash, deadline],
    });
  }

  /** Ask the vault whether a spend would pass right now (read-only). Returns the reason name. */
  async preview(payee: Address, amount: bigint): Promise<string> {
    const code = await this.client.readContract({
      address: this.cfg.vault,
      abi: flowCapVaultAbi,
      functionName: 'previewSpend',
      args: [this.cfg.owner, this.account.address, payee, amount, 0n, 0n],
    });
    return reasonName(Number(code));
  }

  /** Current usage against this key's policy. */
  async usage(): Promise<Usage> {
    const r = await this.client.readContract({
      address: this.cfg.vault,
      abi: flowCapVaultAbi,
      functionName: 'usageOf',
      args: [this.cfg.owner, this.account.address],
    });
    return {
      dailyUsed: r[0], velocityUsed: r[1], velocityTxUsed: r[2], sandboxUsed: r[3],
      totalSpent: r[4], tripped: r[5], revoked: r[6], expiry: BigInt(r[7]),
    };
  }
}
