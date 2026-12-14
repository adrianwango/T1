import { useQuery } from '@tanstack/react-query';
import type { Address, Hex } from 'viem';

export interface GatewayHealth {
  ok: boolean;
  payee: Address;
  vault: Address;
  mock: boolean;
  telegram: boolean;
  queued: number;
  providers: { llm: boolean; search: boolean; scrape: boolean };
}

export interface GatewayReceipt {
  requestId: Hex;
  owner: Address;
  sessionKey: Address;
  api: string;
  amount: string;
  at: number;
  status: 'pending' | 'settled' | 'rejected' | 'expired';
  reason?: string;
}

/** The dashboard reaches the gateway through the dev-server proxy at /gateway. */
export function useGatewayHealth() {
  return useQuery({
    queryKey: ['gateway-health'],
    queryFn: async (): Promise<GatewayHealth | null> => {
      try {
        const res = await fetch('/gateway/health');
        return res.ok ? ((await res.json()) as GatewayHealth) : null;
      } catch {
        return null;
      }
    },
    refetchInterval: 10_000,
  });
}

export function useGatewayReceipts(owner: Address | undefined) {
  return useQuery({
    queryKey: ['gateway-receipts', owner],
    enabled: Boolean(owner),
    queryFn: async (): Promise<GatewayReceipt[]> => {
      try {
        const res = await fetch(`/gateway/v1/receipts?owner=${owner}`);
        if (!res.ok) return [];
        return ((await res.json()) as { receipts: GatewayReceipt[] }).receipts;
      } catch {
        return [];
      }
    },
    refetchInterval: 5_000,
  });
}
