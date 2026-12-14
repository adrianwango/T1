import {
  type Address,
  type Hex,
  type LocalAccount,
  bytesToHex,
  keccak256,
  toBytes,
} from 'viem';
import { ARC_TESTNET_CHAIN_ID } from './constants';

/** Signed spend authorisation. Mirrors `FlowCapVault.Voucher` (EIP-712 type `Spend`). */
export interface Voucher {
  owner: Address;
  sessionKey: Address;
  payee: Address;
  /** USDC atomic units (6 decimals). */
  amount: bigint;
  requestId: Hex;
  /** Unix seconds. The vault rejects deadlines more than one hour away. */
  deadline: bigint;
  payloadHash: Hex;
}

export const voucherTypes = {
  Spend: [
    { name: 'owner', type: 'address' },
    { name: 'sessionKey', type: 'address' },
    { name: 'payee', type: 'address' },
    { name: 'amount', type: 'uint256' },
    { name: 'requestId', type: 'bytes32' },
    { name: 'deadline', type: 'uint64' },
    { name: 'payloadHash', type: 'bytes32' },
  ],
} as const;

export interface VaultDomain {
  chainId: number;
  vault: Address;
}

export function voucherDomain({ chainId, vault }: VaultDomain) {
  return { name: 'FlowCapVault', version: '1', chainId, verifyingContract: vault } as const;
}

/** Random 32-byte request id (replay protection key on the vault). */
export function randomRequestId(): Hex {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return bytesToHex(bytes);
}

/**
 * Binds a payment to one concrete request. The vault stores it as `payloadHash`, so the
 * repeat circuit breaker can spot an agent stuck in a loop and the gateway can refuse a
 * voucher that was signed for a different request.
 */
export function hashRequest(method: string, pathAndQuery: string, body: string): Hex {
  return keccak256(toBytes(`${method.toUpperCase()} ${pathAndQuery}\n${body}`));
}

/** Signs a voucher with the agent's session key. The key can only ever authorise vault spends. */
export async function signVoucher(
  account: Pick<LocalAccount, 'signTypedData'>,
  domain: VaultDomain,
  voucher: Voucher,
): Promise<Hex> {
  return account.signTypedData({
    domain: voucherDomain(domain),
    types: voucherTypes,
    primaryType: 'Spend',
    message: voucher,
  });
}

/** Wire format of the `X-PAYMENT` header (x402 envelope, scheme `flowcap-voucher`). */
export interface PaymentPayload {
  x402Version: 1;
  scheme: 'flowcap-voucher';
  network: 'arc-testnet';
  payload: {
    voucher: {
      owner: Address;
      sessionKey: Address;
      payee: Address;
      amount: string;
      requestId: Hex;
      deadline: string;
      payloadHash: Hex;
    };
    signature: Hex;
  };
}

export function encodePayment(voucher: Voucher, signature: Hex): string {
  const body: PaymentPayload = {
    x402Version: 1,
    scheme: 'flowcap-voucher',
    network: 'arc-testnet',
    payload: {
      voucher: {
        ...voucher,
        amount: voucher.amount.toString(),
        deadline: voucher.deadline.toString(),
      },
      signature,
    },
  };
  return btoa(JSON.stringify(body));
}

export function decodePayment(header: string): { voucher: Voucher; signature: Hex } {
  const parsed = JSON.parse(atob(header)) as PaymentPayload;
  if (parsed.x402Version !== 1 || parsed.scheme !== 'flowcap-voucher') {
    throw new Error('Unsupported payment scheme');
  }
  const v = parsed.payload.voucher;
  return {
    voucher: { ...v, amount: BigInt(v.amount), deadline: BigInt(v.deadline) },
    signature: parsed.payload.signature,
  };
}

/** Shape of one entry in a 402 response `accepts` array. */
export interface PaymentRequirement {
  scheme: 'flowcap-voucher';
  network: 'arc-testnet';
  chainId: number;
  /** USDC atomic units (6 decimals). */
  maxAmountRequired: string;
  resource: string;
  description: string;
  payTo: Address;
  asset: Address;
  maxTimeoutSeconds: number;
  extra: { vault: Address; name: 'FlowCapVault'; version: '1' };
}

export interface PaymentRequired {
  x402Version: 1;
  error: string;
  accepts: PaymentRequirement[];
}

export const DEFAULT_CHAIN_ID = ARC_TESTNET_CHAIN_ID;
