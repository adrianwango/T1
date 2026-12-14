import { useEffect, useRef, useState } from 'react';
import { type Address, type Hex, decodeEventLog, hexToBigInt, pad, toHex } from 'viem';
import { usePublicClient } from 'wagmi';
import { flowCapVaultAbi } from '@flowcap/sdk';
import { DEPLOY_BLOCK, VAULT_ADDRESS } from '@/lib/env';

export interface VaultEvent {
  name: string;
  args: Record<string, unknown>;
  blockNumber: bigint;
  logIndex: number;
  txHash: Hex;
}

export interface ScanStatus {
  scanned: bigint;
  head: bigint;
  loading: boolean;
  error: string | null;
}

interface Cache {
  lastBlock: string;
  events: Array<Omit<VaultEvent, 'blockNumber' | 'args'> & { blockNumber: string; args: Record<string, unknown> }>;
}

const bigintReplacer = (_k: string, v: unknown) => (typeof v === 'bigint' ? { __bigint: v.toString() } : v);
const bigintReviver = (_k: string, v: unknown) =>
  v && typeof v === 'object' && '__bigint' in (v as object) ? BigInt((v as { __bigint: string }).__bigint) : v;

const POLL_MS = 6000;
const START_CHUNK = 20_000n;
const MIN_CHUNK = 500n;

/**
 * Scans every vault event for one owner. It starts at the contract's deployment block (never block 0),
 * walks forward in bounded chunks, remembers progress in localStorage, then polls for new blocks.
 */
export function useVaultEvents(owner: Address | undefined) {
  const client = usePublicClient();
  const [events, setEvents] = useState<VaultEvent[]>([]);
  const [status, setStatus] = useState<ScanStatus>({ scanned: 0n, head: 0n, loading: false, error: null });
  const chunkRef = useRef(START_CHUNK);

  useEffect(() => {
    if (!owner || !client) return;
    let cancelled = false;
    const cacheKey = `flowcap:events:${VAULT_ADDRESS}:${owner}`.toLowerCase();
    let lastBlock = DEPLOY_BLOCK > 0n ? DEPLOY_BLOCK - 1n : 0n;
    let all: VaultEvent[] = [];

    try {
      const raw = localStorage.getItem(cacheKey);
      if (raw) {
        const cache = JSON.parse(raw, bigintReviver) as Cache;
        lastBlock = BigInt(cache.lastBlock);
        all = cache.events.map((e) => ({ ...e, blockNumber: BigInt(e.blockNumber) }));
      }
    } catch {
      all = [];
    }
    setEvents(all);

    const topicOwner = pad(owner, { size: 32 });
    let running = false;

    async function scan() {
      if (running || cancelled || !client) return;
      running = true;
      try {
        const head = await client.getBlockNumber();
        setStatus((s) => ({ ...s, head, loading: lastBlock < head, error: null }));
        while (lastBlock < head && !cancelled) {
          const from = lastBlock + 1n;
          const to = from + chunkRef.current - 1n > head ? head : from + chunkRef.current - 1n;
          try {
            const logs = (await client.request({
              method: 'eth_getLogs',
              params: [{ address: VAULT_ADDRESS, fromBlock: toHex(from), toBlock: toHex(to), topics: [null, topicOwner] }],
            })) as Array<{ data: Hex; topics: [Hex, ...Hex[]]; blockNumber: Hex; logIndex: Hex; transactionHash: Hex }>;
            for (const log of logs) {
              try {
                const decoded = decodeEventLog({ abi: flowCapVaultAbi, data: log.data, topics: log.topics });
                all.push({
                  name: decoded.eventName,
                  args: (decoded.args ?? {}) as Record<string, unknown>,
                  blockNumber: hexToBigInt(log.blockNumber),
                  logIndex: Number(hexToBigInt(log.logIndex)),
                  txHash: log.transactionHash,
                });
              } catch {
                // Unknown topic: ignore.
              }
            }
            lastBlock = to;
            setStatus((s) => ({ ...s, scanned: lastBlock }));
          } catch (err) {
            if (chunkRef.current > MIN_CHUNK) {
              chunkRef.current = chunkRef.current / 2n; // RPC refused the range: shrink and retry
              continue;
            }
            throw err;
          }
        }
        if (!cancelled) {
          setEvents([...all]);
          setStatus((s) => ({ ...s, scanned: lastBlock, loading: false }));
          const cache: Cache = {
            lastBlock: lastBlock.toString(),
            events: all.map((e) => ({ ...e, blockNumber: e.blockNumber.toString() })),
          };
          localStorage.setItem(cacheKey, JSON.stringify(cache, bigintReplacer));
        }
      } catch (err) {
        if (!cancelled) setStatus((s) => ({ ...s, loading: false, error: err instanceof Error ? err.message.slice(0, 120) : 'scan failed' }));
      } finally {
        running = false;
      }
    }

    void scan();
    const id = setInterval(() => void scan(), POLL_MS);
    return () => {
      cancelled = true;
      clearInterval(id);
    };
  }, [owner, client]);

  return { events, status };
}
