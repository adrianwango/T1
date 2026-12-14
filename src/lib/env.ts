import { type Address, isAddress } from 'viem';

function addr(name: string, value: string | undefined): Address {
  if (!value || !isAddress(value)) throw new Error(`${name} must be set to a valid address in .env`);
  return value;
}

export const VAULT_ADDRESS: Address = addr('VITE_FLOWCAP_VAULT', import.meta.env.VITE_FLOWCAP_VAULT);
export const DEPLOY_BLOCK = BigInt(import.meta.env.VITE_FLOWCAP_DEPLOY_BLOCK ?? '0');
export const REGISTRY_ADDRESS: Address | undefined = isAddress(import.meta.env.VITE_PAYEE_REGISTRY ?? '')
  ? (import.meta.env.VITE_PAYEE_REGISTRY as Address)
  : undefined;
export const RPC_URL: string | undefined = import.meta.env.VITE_ARC_RPC_URL || undefined;
export const WALLETCONNECT_ID: string | undefined = import.meta.env.VITE_WALLETCONNECT_PROJECT_ID || undefined;
