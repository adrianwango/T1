#!/usr/bin/env bun
/**
 * FlowCap emergency CLI. Talks straight to the vault contract, so you can cut an agent off even
 * when the dashboard or the gateway is down.
 *
 *   bun run flowcap keygen
 *   bun run flowcap status <sessionKeyAddress>
 *   bun run flowcap freeze            (stops every agent of the owner at once)
 *   bun run flowcap unfreeze
 *   bun run flowcap revoke <sessionKeyAddress>
 *   bun run flowcap withdraw <usdcAmount> [toAddress]
 *
 * Env: VITE_FLOWCAP_VAULT, FLOWCAP_OWNER_PRIVATE_KEY (freeze/revoke/withdraw), optional RPC_URL_Arc_Testnet.
 * Guardian wallets can run freeze/revoke with --owner <ownerAddress> and FLOWCAP_OWNER_PRIVATE_KEY set to the guardian key.
 */
import { type Address, type Hex, createPublicClient, createWalletClient, formatUnits, http, isAddress, parseUnits } from 'viem';
import { generatePrivateKey, privateKeyToAccount } from 'viem/accounts';
import { flowCapVaultAbi } from '../sdk/src/abi';
import { ARC_TESTNET_EXPLORER, ARC_TESTNET_RPC_URL, USDC_DECIMALS, arcTestnet } from '../sdk/src/constants';

const args = process.argv.slice(2);
const cmd = args[0];

function flag(name: string): string | undefined {
  const i = args.indexOf(`--${name}`);
  return i >= 0 ? args[i + 1] : undefined;
}

function vaultAddress(): Address {
  const v = process.env.VITE_FLOWCAP_VAULT;
  if (!v || !isAddress(v)) fail('VITE_FLOWCAP_VAULT is not set to a valid address');
  return v as Address;
}

function fail(message: string): never {
  console.error(`error: ${message}`);
  process.exit(1);
}

const rpc = process.env.RPC_URL_Arc_Testnet ?? ARC_TESTNET_RPC_URL;
const pub = createPublicClient({ chain: arcTestnet, transport: http(rpc) });

function signer() {
  const key = process.env.FLOWCAP_OWNER_PRIVATE_KEY as Hex | undefined;
  if (!key) fail('FLOWCAP_OWNER_PRIVATE_KEY is not set');
  const account = privateKeyToAccount(key);
  return { account, wallet: createWalletClient({ account, chain: arcTestnet, transport: http(rpc) }) };
}

async function send(write: () => Promise<Hex>, label: string): Promise<void> {
  const hash = await write();
  console.log(`${label}: submitted ${hash}`);
  const receipt = await pub.waitForTransactionReceipt({ hash });
  if (receipt.status !== 'success') fail(`${label} reverted`);
  console.log(`${label}: confirmed ${ARC_TESTNET_EXPLORER}/tx/${hash}`);
}

function requireKeyArg(i: number): Address {
  const v = args[i];
  if (!v || !isAddress(v)) fail('expected a session key address');
  return v as Address;
}

switch (cmd) {
  case 'keygen': {
    const pk = generatePrivateKey();
    console.log(`address:     ${privateKeyToAccount(pk).address}`);
    console.log(`privateKey:  ${pk}`);
    console.log('Store the private key in .env or a secrets manager. It is shown once and never saved by this tool.');
    break;
  }
  case 'status': {
    const key = requireKeyArg(1);
    const { account } = signer();
    const owner = (flag('owner') as Address | undefined) ?? account.address;
    const vault = vaultAddress();
    const [u, balance] = await Promise.all([
      pub.readContract({ address: vault, abi: flowCapVaultAbi, functionName: 'usageOf', args: [owner, key] }),
      pub.readContract({ address: vault, abi: flowCapVaultAbi, functionName: 'balanceOf', args: [owner] }),
    ]);
    const f = (n: bigint) => formatUnits(n, USDC_DECIMALS);
    console.log(JSON.stringify({ owner, key, vaultBalanceUSDC: f(balance), dailyUsedUSDC: f(u[0]), velocityUsedUSDC: f(u[1]), velocityTx: u[2].toString(), sandboxUsedUSDC: f(u[3]), totalSpentUSDC: f(u[4]), tripped: u[5], revoked: u[6] }, null, 2));
    break;
  }
  case 'freeze': {
    const { account, wallet } = signer();
    const owner = (flag('owner') as Address | undefined) ?? account.address;
    await send(() => wallet.writeContract({ address: vaultAddress(), abi: flowCapVaultAbi, functionName: 'freeze', args: [owner] }), 'freeze');
    break;
  }
  case 'unfreeze': {
    const { wallet } = signer();
    await send(() => wallet.writeContract({ address: vaultAddress(), abi: flowCapVaultAbi, functionName: 'unfreeze' }), 'unfreeze');
    break;
  }
  case 'revoke': {
    const key = requireKeyArg(1);
    const { account, wallet } = signer();
    const owner = (flag('owner') as Address | undefined) ?? account.address;
    await send(() => wallet.writeContract({ address: vaultAddress(), abi: flowCapVaultAbi, functionName: 'revokeSession', args: [owner, key] }), 'revoke');
    break;
  }
  case 'withdraw': {
    const amount = args[1];
    if (!amount || Number.isNaN(Number(amount))) fail('usage: withdraw <usdcAmount> [toAddress]');
    const { account, wallet } = signer();
    const to = (args[2] as Address | undefined) ?? account.address;
    if (!isAddress(to)) fail('invalid destination address');
    await send(
      () => wallet.writeContract({ address: vaultAddress(), abi: flowCapVaultAbi, functionName: 'withdraw', args: [parseUnits(amount, USDC_DECIMALS), to] }),
      'withdraw',
    );
    break;
  }
  default:
    console.log('commands: keygen | status <key> | freeze | unfreeze | revoke <key> | withdraw <usdc> [to]');
}
