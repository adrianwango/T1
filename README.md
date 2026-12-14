# FlowCap

Spending control for AI agents on Arc. You deposit USDC into a vault, give each agent a capped session key, and stop any agent instantly. The agent never holds your wallet.

Built with [Arc Studio](https://studio.arc.io)

## What you get

- **Vault and dashboard:** deposit and withdraw USDC, create one key per agent, watch spending live, and use a one-tap kill switch or a freeze for all agents.
- **Spending rules per agent:** a limit per call, a rolling 24 hour limit, a short-window velocity limit (amount and number of calls), allowed-payee modes (Strict, Registry, Micro-sandbox), key expiry, and an automatic freeze when the same request repeats too often.
- **Agent SDK (TypeScript):** wrap any HTTP call so a 402 payment challenge is paid from the vault with no gas. Ready-made tool definitions for LangChain and MCP.
- **Gateway:** a pay-per-call proxy for an LLM (OpenRouter), web search (Tavily) and web scraping (Firecrawl). Small payments are settled in batches. Optional Telegram alerts at 80% of the daily limit.
- **Emergency CLI:** freeze, revoke and withdraw straight from your terminal, even if the dashboard or gateway is down.

Network: Arc Testnet (USDC is the gas token). Current testnet vault: see `AGENTS.md`.

## Tech stack

Solidity 0.8.28 and Foundry, TypeScript, viem, React 18, Vite, Tailwind CSS, wagmi, ConnectKit, Bun.

## Development

Prerequisites: [Bun](https://bun.sh), [Foundry](https://getfoundry.sh), a browser wallet, and testnet USDC on Arc Testnet from the [Circle faucet](https://faucet.circle.com).

```bash
bun install
cp .env.example .env     # then fill in the values below
bun run dev              # dashboard on http://localhost:5173
bun run gateway          # gateway on http://localhost:3001 (set FLOWCAP_MOCK=1 for demo responses)
```

The dashboard talks to the gateway through the `/gateway` proxy configured in `vite.config.ts`.

### Environment variables

| Name | Purpose |
| --- | --- |
| `VITE_FLOWCAP_VAULT` | Vault contract address used by the dashboard, gateway, SDK examples and CLI. |
| `VITE_FLOWCAP_DEPLOY_BLOCK` | Block where the vault was deployed. Event scans start here, never at block 0. |
| `VITE_PAYEE_REGISTRY` | Optional reputation registry address for Registry mode. |
| `VITE_ARC_RPC_URL` | Optional RPC override for the dashboard. |
| `VITE_WALLETCONNECT_PROJECT_ID` | Optional. Injected browser wallets work without it. |
| `GATEWAY_PORT` | Gateway port (default 3001). |
| `RELAYER_PRIVATE_KEY` | Gateway wallet. Receives API payments and pays gas for batch settlement. Generate with `bun run flowcap keygen` and fund it with Arc USDC. |
| `GATEWAY_PAYEE` | Optional separate payee address. Defaults to the relayer address. |
| `RPC_URL_Arc_Testnet` | Optional RPC override for gateway and CLI. |
| `OPENROUTER_API_KEY`, `TAVILY_API_KEY`, `FIRECRAWL_API_KEY` | Upstream provider keys. A route without its key answers 503. |
| `FLOWCAP_MOCK` | Set to `1` to serve canned provider responses for demos. |
| `PRICE_LLM_USDC`, `PRICE_SEARCH_USDC`, `PRICE_SCRAPE_USDC` | Optional per-call price overrides in USDC. |
| `SETTLE_THRESHOLD_USDC`, `SETTLE_MAX_AGE_SECONDS` | When queued payments are settled. Defaults: 0.10 USDC or 60 seconds. |
| `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` | Optional alerts. |
| `FLOWCAP_OWNER_PRIVATE_KEY` | Owner (or guardian) key for the CLI. Prefer a hardware wallet for real funds. |
| `RPC_PROXY_BASE_URL`, `RPC_PROXY_TOKEN`, `RPC_PROXY_CHAINS` | Optional. Provisioned by Arc Studio; not needed elsewhere. |

Never commit `.env`. Values with a `VITE_` prefix are public and shipped to the browser.

### Scripts

```bash
bun run build            # type-check and build the dashboard
bun run check            # lint and type-check
bun run test:sdk         # SDK tests
forge test               # contract tests (needs lib/forge-std, see below)
bun run abi              # regenerate sdk/src/abi.ts after forge build
bun run flowcap          # emergency CLI
```

Contract tests need forge-std: `git clone --depth 1 https://github.com/foundry-rs/forge-std lib/forge-std`.

## Use the SDK in an agent

```ts
import { FlowCapAgent, flowCapTools } from '@flowcap/sdk';

const agent = new FlowCapAgent({
  sessionKey: process.env.FLOWCAP_SESSION_KEY as `0x${string}`,
  owner: process.env.FLOWCAP_OWNER as `0x${string}`,
  vault: process.env.FLOWCAP_VAULT as `0x${string}`,
});

const res = await agent.fetch('http://localhost:3001/v1/search', {
  method: 'POST',
  headers: { 'content-type': 'application/json' },
  body: JSON.stringify({ query: 'Arc USDC gas' }),
});

// LangChain / MCP: flowCapTools(agent, gatewayUrl) returns { name, description, inputSchema, handler } objects.
```

## Emergency CLI

```bash
bun run flowcap keygen
bun run flowcap status <agentKeyAddress>
bun run flowcap freeze
bun run flowcap revoke <agentKeyAddress>
bun run flowcap withdraw 5.00
```

## Project layout

```
contracts/   Vault, registry, sliding-window library and Foundry tests
sdk/         Agent SDK
gateway/     Pay-per-call proxy and batch settler
cli/         Emergency CLI
src/         Dashboard
scripts/     ABI generation and a gateway smoke test
```

## Status and limits

- Testnet only. The contracts have had automated tests and two review rounds, not an independent third-party audit. Get one before holding real funds.
- The fee is off in the testnet deployment.
- The reputation registry is an interface. A curated registry contract is included; a Kyro adapter is not.
- The Python SDK, department budgets, accounting exports and the pilot program are not built yet.
