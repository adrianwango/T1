import { useCallback, useState } from 'react';
import { toast } from 'sonner';
import type { Abi, Address, Hex } from 'viem';
import { useAccount, usePublicClient, useSwitchChain, useWriteContract } from 'wagmi';
import { ARC_TESTNET_CHAIN_ID } from '@flowcap/sdk';
import { parseOnchainError } from '@/lib/format';

export interface TxRequest {
  address: Address;
  abi: Abi | readonly unknown[];
  functionName: string;
  args?: readonly unknown[];
}

export type TxPhase = 'idle' | 'wallet' | 'confirming';

/**
 * One place for the write flow: switch to Arc Testnet, sign in the wallet, wait for a real receipt.
 * Resolves to the tx hash on success and null if the user cancelled or the transaction failed.
 */
export function useTx() {
  const { chainId } = useAccount();
  const { switchChainAsync } = useSwitchChain();
  const { writeContractAsync } = useWriteContract();
  const client = usePublicClient({ chainId: ARC_TESTNET_CHAIN_ID });
  const [phase, setPhase] = useState<TxPhase>('idle');

  const run = useCallback(
    async (req: TxRequest, label: string): Promise<Hex | null> => {
      try {
        if (chainId !== ARC_TESTNET_CHAIN_ID) await switchChainAsync({ chainId: ARC_TESTNET_CHAIN_ID });
        setPhase('wallet');
        const hash = await writeContractAsync({
          address: req.address,
          abi: req.abi as Abi,
          functionName: req.functionName,
          args: req.args as unknown[] | undefined,
          chainId: ARC_TESTNET_CHAIN_ID,
        });
        setPhase('confirming');
        const receipt = await client?.waitForTransactionReceipt({ hash });
        if (receipt && receipt.status !== 'success') {
          toast.error(`${label} failed onchain.`);
          return null;
        }
        toast.success(`${label} confirmed.`);
        return hash;
      } catch (err) {
        const msg = parseOnchainError(err);
        if (msg) toast.error(msg);
        return null;
      } finally {
        setPhase('idle');
      }
    },
    [chainId, client, switchChainAsync, writeContractAsync],
  );

  return { run, phase, busy: phase !== 'idle' };
}
