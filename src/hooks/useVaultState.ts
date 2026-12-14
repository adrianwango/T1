import { useMemo } from 'react';
import { type Address, erc20Abi } from 'viem';
import { useReadContracts } from 'wagmi';
import { ARC_TESTNET_CHAIN_ID, ARC_USDC_ADDRESS, flowCapVaultAbi } from '@flowcap/sdk';
import { VAULT_ADDRESS } from '@/lib/env';
import type { VaultEvent } from './useVaultEvents';

const POLL = 6000;

export function useVaultState(owner: Address | undefined) {
  const { data, refetch } = useReadContracts({
    allowFailure: false,
    query: { enabled: Boolean(owner), refetchInterval: POLL },
    contracts: owner
      ? ([
          { chainId: ARC_TESTNET_CHAIN_ID, address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'balanceOf', args: [owner] },
          { chainId: ARC_TESTNET_CHAIN_ID, address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'frozen', args: [owner] },
          { chainId: ARC_TESTNET_CHAIN_ID, address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'guardian', args: [owner] },
          { chainId: ARC_TESTNET_CHAIN_ID, address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'registry', args: [owner] },
          { chainId: ARC_TESTNET_CHAIN_ID, address: ARC_USDC_ADDRESS, abi: erc20Abi, functionName: 'balanceOf', args: [owner] },
          { chainId: ARC_TESTNET_CHAIN_ID, address: ARC_USDC_ADDRESS, abi: erc20Abi, functionName: 'allowance', args: [owner, VAULT_ADDRESS] },
        ] as const)
      : [],
  });
  const [vaultBalance, frozen, guardian, registry, walletUsdc, allowance] = (data ?? []) as unknown as [
    bigint, boolean, Address, Address, bigint, bigint,
  ];
  return {
    ready: Boolean(data),
    vaultBalance: vaultBalance ?? 0n,
    frozen: frozen ?? false,
    guardian: guardian as Address | undefined,
    registry: registry as Address | undefined,
    walletUsdc: walletUsdc ?? 0n,
    allowance: allowance ?? 0n,
    refetch,
  };
}

export interface SessionPolicy {
  maxPerTx: bigint;
  dailyCap: bigint;
  velocityCap: bigint;
  velocityWindow: number;
  velocityMaxTx: number;
  repeatLimit: number;
  mode: number;
  sandboxDailyCap: bigint;
  registryMinScore: bigint;
  expiry: bigint;
}

export interface SessionView {
  key: Address;
  policy: SessionPolicy;
  revoked: boolean;
  tripped: boolean;
  dailyUsed: bigint;
  velocityUsed: bigint;
  velocityTxUsed: bigint;
  sandboxUsed: bigint;
  totalSpent: bigint;
}

export function sessionKeysFrom(events: VaultEvent[]): Address[] {
  const seen = new Set<string>();
  const keys: Address[] = [];
  for (const e of events) {
    if (e.name === 'SessionCreated') {
      const key = e.args.key as Address;
      if (!seen.has(key.toLowerCase())) {
        seen.add(key.toLowerCase());
        keys.push(key);
      }
    }
  }
  return keys.reverse();
}

export function useSessions(owner: Address | undefined, keys: Address[]) {
  const { data, refetch } = useReadContracts({
    allowFailure: false,
    query: { enabled: Boolean(owner) && keys.length > 0, refetchInterval: POLL },
    contracts: owner
      ? keys.flatMap((key) => [
          { chainId: ARC_TESTNET_CHAIN_ID, address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'getSession', args: [owner, key] } as const,
          { chainId: ARC_TESTNET_CHAIN_ID, address: VAULT_ADDRESS, abi: flowCapVaultAbi, functionName: 'usageOf', args: [owner, key] } as const,
        ])
      : [],
  });

  const sessions = useMemo<SessionView[]>(() => {
    if (!data) return [];
    const rows = data as unknown as unknown[];
    return keys.map((key, i) => {
      const s = rows[i * 2] as readonly [SessionPolicy, boolean, boolean, boolean];
      const u = rows[i * 2 + 1] as readonly [bigint, bigint, bigint, bigint, bigint, boolean, boolean, bigint];
      return {
        key,
        policy: s[0],
        revoked: s[2] || u[6],
        tripped: s[3] || u[5],
        dailyUsed: u[0],
        velocityUsed: u[1],
        velocityTxUsed: u[2],
        sandboxUsed: u[3],
        totalSpent: u[4],
      };
    });
  }, [data, keys]);

  return { sessions, refetch };
}
