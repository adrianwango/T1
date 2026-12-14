# AGENTS.md

Project memory for coding agents working on FlowCap.

## Deployed contracts (Arc Testnet, chain id 5042002)

| Contract | Address | Notes |
| --- | --- | --- |
| FlowCapVault | `0xbc43263890f3e7223d055c7f756d64170a0258f2` | Deploy block 77305644. Fee admin is the zero address, so fees are permanently off. Direct-spend minimum is 0.10 USDC. USDC token is `0x3600000000000000000000000000000000000000`. |
| PayeeRegistry | not deployed | The platform deployer wallet would own it and the user could not set scores. Deploy it from the user's own wallet, then set `VITE_PAYEE_REGISTRY`. |

Deploy tx: `0x8ca8b889e97ac8d636e86673dffdb5a821af3308465b6b719e4923ac553e07eb`.

## Decisions

- One multi-tenant vault. Balances and policies are per owner.
- Session keys can only spend. Owner or guardian can freeze or revoke; only the owner can withdraw.
- Windows are conservative sliding buckets (never shorter than configured). No midnight reset.
- Micro payments use EIP-712 vouchers settled in batches. The gateway previews each spend against the vault, counting vouchers not yet settled.
- The x402-style 402 flow uses a custom scheme, `flowcap-voucher`. It is not Circle's Gateway batching scheme.
- Money values are USDC in the 6-decimal ERC-20 view. Never mix with the 18-decimal native gas view.
- Known gaps: the last two circuit-breaker fixes were verified by tests but not re-reviewed (review round cap reached); the live settlement path was not exercised because the relayer wallet is unfunded.

## Commands

- `bun run check` (lint and typecheck), `bun run test:sdk`, `forge test`, `bun run gateway`, `bun run dev`.
- After changing a contract: `forge build && bun run abi`.

## Rules for this repo

- Never commit `.env`. Keep secrets out of `VITE_` variables.
- Do not hardcode RPC URLs or addresses in source. Chain facts live in `sdk/src/constants.ts`; addresses come from `.env`.
- Event scans must start at `VITE_FLOWCAP_DEPLOY_BLOCK`, never block 0.
