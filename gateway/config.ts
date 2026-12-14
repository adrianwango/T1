import { type Address, type Hex, isAddress } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { ARC_TESTNET_CHAIN_ID, ARC_TESTNET_RPC_URL } from '../sdk/src/constants';

/**
 * RPC resolution order (see the platform RPC rule): per-chain override, then the sandbox RPC proxy
 * when this chain is listed, then the public endpoint. Never log the resolved URL, it can carry a token.
 */
function resolveRpcUrl(): string {
  const chainKey = 'Arc_Testnet';
  const override = process.env[`RPC_URL_${chainKey}`];
  if (override) return override;
  const proxyChains = (process.env.RPC_PROXY_CHAINS || '').split(',');
  if (process.env.RPC_PROXY_BASE_URL && proxyChains.includes(chainKey)) {
    return `${process.env.RPC_PROXY_BASE_URL}/api/rpc/${chainKey}?_rpc_token=${process.env.RPC_PROXY_TOKEN}`;
  }
  return ARC_TESTNET_RPC_URL;
}

function requireAddress(name: string): Address {
  const v = process.env[name];
  if (!v || !isAddress(v)) throw new Error(`${name} must be set to a valid address in .env`);
  return v;
}

function usdcToAtomic(value: string | undefined, fallback: bigint): bigint {
  if (!value) return fallback;
  const [whole, frac = ''] = value.split('.');
  return BigInt(whole || '0') * 1_000_000n + BigInt((frac + '000000').slice(0, 6));
}

export interface RouteDef {
  id: 'llm' | 'search' | 'scrape';
  path: string;
  description: string;
  /** USDC atomic units (6 decimals). Flat price per call. */
  price: bigint;
}

export function loadConfig() {
  const relayerKey = process.env.RELAYER_PRIVATE_KEY as Hex | undefined;
  if (!relayerKey) {
    throw new Error('RELAYER_PRIVATE_KEY is not set. Run `bun run flowcap keygen`, put it in .env and fund it with Arc USDC.');
  }
  const relayer = privateKeyToAccount(relayerKey);
  const payee = (process.env.GATEWAY_PAYEE as Address | undefined) ?? relayer.address;
  const mock = process.env.FLOWCAP_MOCK === '1';

  const routes: RouteDef[] = [
    { id: 'llm', path: '/v1/llm/chat', description: 'LLM chat completion (OpenRouter)', price: usdcToAtomic(process.env.PRICE_LLM_USDC, 5_000n) },
    { id: 'search', path: '/v1/search', description: 'Web search (Tavily)', price: usdcToAtomic(process.env.PRICE_SEARCH_USDC, 5_000n) },
    { id: 'scrape', path: '/v1/scrape', description: 'Web page to markdown (Firecrawl)', price: usdcToAtomic(process.env.PRICE_SCRAPE_USDC, 10_000n) },
  ];

  return {
    port: Number(process.env.GATEWAY_PORT ?? 3001),
    chainId: ARC_TESTNET_CHAIN_ID,
    rpcUrl: resolveRpcUrl(),
    vault: requireAddress('VITE_FLOWCAP_VAULT'),
    relayer,
    payee,
    mock,
    routes,
    settleThreshold: usdcToAtomic(process.env.SETTLE_THRESHOLD_USDC, 100_000n),
    settleMaxAgeMs: Number(process.env.SETTLE_MAX_AGE_SECONDS ?? 60) * 1000,
    providers: {
      openrouter: process.env.OPENROUTER_API_KEY,
      tavily: process.env.TAVILY_API_KEY,
      firecrawl: process.env.FIRECRAWL_API_KEY,
    },
    llmModel: process.env.OPENROUTER_MODEL ?? 'openai/gpt-4o-mini',
    telegram: {
      token: process.env.TELEGRAM_BOT_TOKEN,
      chatId: process.env.TELEGRAM_CHAT_ID,
    },
    dataDir: new URL('./data/', import.meta.url).pathname,
  };
}

export type GatewayConfig = ReturnType<typeof loadConfig>;
