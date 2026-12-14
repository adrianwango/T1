import { defineChain } from 'viem';

/** Arc Testnet chain facts (Circle docs: chain id 5042002, USDC is the native gas token). */
export const ARC_TESTNET_CHAIN_ID = 5042002;
export const ARC_TESTNET_RPC_URL = 'https://rpc.testnet.arc.io';
export const ARC_TESTNET_EXPLORER = 'https://explorer.testnet.arc.io';

/** USDC is a fixed predeploy at the same address on every Arc network. ERC-20 view = 6 decimals. */
export const ARC_USDC_ADDRESS = '0x3600000000000000000000000000000000000000' as const;
export const USDC_DECIMALS = 6;

export const arcTestnet = defineChain({
  id: ARC_TESTNET_CHAIN_ID,
  name: 'Arc Testnet',
  nativeCurrency: { name: 'USDC', symbol: 'USDC', decimals: 18 },
  rpcUrls: { default: { http: [ARC_TESTNET_RPC_URL] } },
  blockExplorers: { default: { name: 'Arc Explorer', url: ARC_TESTNET_EXPLORER } },
  testnet: true,
});

/** Mirrors the Solidity `Reason` enum in FlowCapVault.sol (order matters). */
export const REASONS = [
  'NONE', 'BAD_AMOUNT', 'DEADLINE', 'NO_SESSION', 'REVOKED', 'TRIPPED', 'FROZEN',
  'KEY_EXPIRED', 'REPLAY', 'OVER_PER_TX', 'PAYEE_NOT_ALLOWED', 'SANDBOX_CAP',
  'DAILY_CAP', 'VELOCITY_CAP', 'VELOCITY_TX_LIMIT', 'INSUFFICIENT_BALANCE',
  'BAD_SIGNATURE', 'TRANSFER_FAILED', 'BREAKER_TRIPPED', 'BELOW_DIRECT_MIN',
  'PAYLOAD_REQUIRED',
] as const;
export type Reason = (typeof REASONS)[number];

export function reasonName(code: number): Reason | `UNKNOWN_${number}` {
  return REASONS[code] ?? (`UNKNOWN_${code}` as const);
}

export const MODES = ['STRICT', 'REGISTRY', 'SANDBOX'] as const;
export type Mode = (typeof MODES)[number];

/** Default minimum for the direct (non-batched) onchain spend path: $0.10. */
export const DEFAULT_MIN_DIRECT_SPEND = 100_000n;
