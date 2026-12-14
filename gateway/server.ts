import { type Address, createPublicClient, createWalletClient, http, recoverTypedDataAddress } from 'viem';
import { flowCapVaultAbi } from '../sdk/src/abi';
import { ARC_TESTNET_CHAIN_ID, ARC_USDC_ADDRESS, arcTestnet, reasonName } from '../sdk/src/constants';
import {
  type PaymentRequired,
  decodePayment,
  hashRequest,
  voucherDomain,
  voucherTypes,
} from '../sdk/src/voucher';
import { Alerts } from './alerts';
import { type RouteDef, loadConfig } from './config';
import { Ledger } from './ledger';
import { UpstreamError, callUpstream, providerConfigured, validateInput } from './providers';
import { Settler } from './settler';

const cfg = loadConfig();
const ledger = new Ledger(cfg.dataDir);
const alerts = new Alerts(cfg.telegram);
const transport = http(cfg.rpcUrl);
const pub = createPublicClient({ chain: arcTestnet, transport });
const wallet = createWalletClient({ account: cfg.relayer, chain: arcTestnet, transport });
const settler = new Settler(cfg, ledger, alerts, pub, wallet);
settler.start();

const ALERT_RATIO = 0.8;
const alerted = new Set<string>();
const MIN_REMAINING_SECONDS = 60;
const MAX_REMAINING_SECONDS = 3600;

const json = (data: unknown, status = 200, headers: Record<string, string> = {}) =>
  new Response(JSON.stringify(data, (_k, v) => (typeof v === 'bigint' ? v.toString() : v)), {
    status,
    headers: { 'content-type': 'application/json', 'access-control-allow-origin': '*', ...headers },
  });

function challenge(route: RouteDef, url: URL, error: string): Response {
  const body: PaymentRequired = {
    x402Version: 1,
    error,
    accepts: [
      {
        scheme: 'flowcap-voucher',
        network: 'arc-testnet',
        chainId: ARC_TESTNET_CHAIN_ID,
        maxAmountRequired: route.price.toString(),
        resource: url.toString(),
        description: route.description,
        payTo: cfg.payee,
        asset: ARC_USDC_ADDRESS,
        maxTimeoutSeconds: MAX_REMAINING_SECONDS,
        extra: { vault: cfg.vault, name: 'FlowCapVault', version: '1' },
      },
    ],
  };
  return json(body, 402);
}

/** Sends a Telegram alert once when a key crosses 80% of its daily cap, and re-arms when it drops below. */
async function checkBudgetAlert(owner: Address, key: Address): Promise<void> {
  if (!alerts.enabled) return;
  const [session, usage] = await Promise.all([
    pub.readContract({ address: cfg.vault, abi: flowCapVaultAbi, functionName: 'getSession', args: [owner, key] }),
    pub.readContract({ address: cfg.vault, abi: flowCapVaultAbi, functionName: 'usageOf', args: [owner, key] }),
  ]);
  const cap = session[0].dailyCap;
  if (cap === 0n) return;
  const pending = ledger.pendingFor(owner, key);
  const used = usage[0] + pending.amount;
  const id = `${owner}:${key}`.toLowerCase();
  const ratio = Number((used * 10_000n) / cap) / 10_000;
  if (ratio >= ALERT_RATIO && !alerted.has(id)) {
    alerted.add(id);
    await alerts.send(`FlowCap: agent key ${key} used ${(ratio * 100).toFixed(0)}% of its 24h cap (${Number(used) / 1e6} of ${Number(cap) / 1e6} USDC).`);
  } else if (ratio < ALERT_RATIO) {
    alerted.delete(id);
  }
}

async function handlePaid(route: RouteDef, req: Request, url: URL): Promise<Response> {
  const bodyText = req.method === 'GET' ? '' : await req.text();
  let input: unknown = {};
  if (bodyText) {
    try {
      input = JSON.parse(bodyText);
    } catch {
      return json({ error: 'Invalid JSON body' }, 400);
    }
  }
  // Validate first: a malformed request must never reach the payment step.
  const invalid = validateInput(route.id, input);
  if (invalid) return json({ error: invalid }, 400);
  if (!providerConfigured(route.id, cfg)) {
    return json({ error: `Provider for ${route.id} is not configured on this gateway` }, 503);
  }

  const header = req.headers.get('x-payment');
  if (!header) return challenge(route, url, 'Payment required');

  let decoded: ReturnType<typeof decodePayment>;
  try {
    decoded = decodePayment(header);
  } catch {
    return challenge(route, url, 'Malformed X-PAYMENT header');
  }
  const { voucher, signature } = decoded;
  const nowSec = Math.floor(Date.now() / 1000);
  const expectedHash = hashRequest(req.method, url.pathname + url.search, bodyText);

  if (voucher.payee.toLowerCase() !== cfg.payee.toLowerCase()) return challenge(route, url, 'Voucher payee mismatch');
  if (voucher.amount < route.price) return challenge(route, url, 'Voucher amount below price');
  if (voucher.payloadHash !== expectedHash) return challenge(route, url, 'Voucher is bound to a different request');
  const remaining = Number(voucher.deadline) - nowSec;
  if (remaining < MIN_REMAINING_SECONDS || remaining > MAX_REMAINING_SECONDS) {
    return challenge(route, url, `Voucher deadline must be ${MIN_REMAINING_SECONDS}s to ${MAX_REMAINING_SECONDS}s ahead`);
  }
  if (ledger.hasSeen(voucher.requestId, voucher.owner, voucher.sessionKey)) {
    return json({ error: 'Voucher already used (replay)' }, 409);
  }

  let signer: Address;
  try {
    signer = await recoverTypedDataAddress({
      domain: voucherDomain({ chainId: cfg.chainId, vault: cfg.vault }),
      types: voucherTypes,
      primaryType: 'Spend',
      message: voucher,
      signature,
    });
  } catch {
    return challenge(route, url, 'Bad voucher signature');
  }
  if (signer.toLowerCase() !== voucher.sessionKey.toLowerCase()) return challenge(route, url, 'Bad voucher signature');

  // Ask the vault whether this spend would pass, counting everything already accepted but not yet settled.
  const pending = ledger.pendingFor(voucher.owner, voucher.sessionKey);
  const code = await pub.readContract({
    address: cfg.vault,
    abi: flowCapVaultAbi,
    functionName: 'previewSpend',
    args: [voucher.owner, voucher.sessionKey, voucher.payee, voucher.amount, pending.amount, pending.count],
  });
  if (code !== 0) {
    const reason = reasonName(Number(code));
    void alerts.send(`FlowCap: gateway refused a spend (${reason}) for agent key ${voucher.sessionKey}.`);
    return json({ error: 'Spend not allowed by vault policy', reason }, 403);
  }

  // Reserve the voucher before calling upstream so concurrent requests cannot overspend the caps.
  const queued = {
    owner: voucher.owner,
    sessionKey: voucher.sessionKey,
    payee: voucher.payee,
    amount: voucher.amount.toString(),
    requestId: voucher.requestId,
    deadline: voucher.deadline.toString(),
    payloadHash: voucher.payloadHash,
    signature,
    queuedAt: Date.now(),
    routeId: route.id,
  };
  ledger.enqueue(queued, {
    requestId: voucher.requestId,
    owner: voucher.owner,
    sessionKey: voucher.sessionKey,
    api: route.id,
    amount: voucher.amount.toString(),
    at: Date.now(),
    status: 'pending',
  });

  try {
    const upstream = await callUpstream(route.id, input, cfg);
    void checkBudgetAlert(voucher.owner, voucher.sessionKey).catch(() => undefined);
    const receipt = btoa(JSON.stringify({ success: true, requestId: voucher.requestId, amount: voucher.amount.toString(), settlement: 'batched' }));
    return json(upstream, 200, { 'x-payment-response': receipt });
  } catch (err) {
    // Upstream failed: the agent is not charged. Pull the voucher out of the queue.
    ledger.removeFromQueue(new Set([voucher.requestId]));
    ledger.updateReceipt(voucher.requestId, { status: 'rejected', reason: 'UPSTREAM_FAILED' });
    const status = err instanceof UpstreamError ? err.status : 502;
    return json({ error: 'Upstream provider failed. You were not charged.' }, status);
  }
}

const server = Bun.serve({
  port: cfg.port,
  async fetch(req) {
    const url = new URL(req.url);
    if (req.method === 'OPTIONS') {
      return new Response(null, {
        status: 204,
        headers: {
          'access-control-allow-origin': '*',
          'access-control-allow-headers': 'content-type, x-payment',
          'access-control-expose-headers': 'x-payment-response',
        },
      });
    }
    if (url.pathname === '/health') {
      return json({
        ok: true,
        chainId: cfg.chainId,
        vault: cfg.vault,
        payee: cfg.payee,
        mock: cfg.mock,
        telegram: alerts.enabled,
        queued: ledger.queue.length,
        providers: {
          llm: providerConfigured('llm', cfg),
          search: providerConfigured('search', cfg),
          scrape: providerConfigured('scrape', cfg),
        },
      });
    }
    if (url.pathname === '/v1/catalog') {
      return json({
        vault: cfg.vault,
        payee: cfg.payee,
        asset: ARC_USDC_ADDRESS,
        chainId: cfg.chainId,
        settleThreshold: cfg.settleThreshold,
        routes: cfg.routes.map((r) => ({ id: r.id, path: r.path, description: r.description, price: r.price })),
      });
    }
    if (url.pathname === '/v1/receipts' && req.method === 'GET') {
      const limit = Math.min(Number(url.searchParams.get('limit') ?? 200), 500);
      return json({ receipts: ledger.receiptsFor(url.searchParams.get('owner') ?? undefined, limit) });
    }
    const route = cfg.routes.find((r) => r.path === url.pathname);
    if (route && req.method === 'POST') return handlePaid(route, req, url);
    return json({ error: 'Not found' }, 404);
  },
});

console.log(`FlowCap gateway on :${server.port} | payee ${cfg.payee} | vault ${cfg.vault}${cfg.mock ? ' | MOCK providers' : ''}`);

async function shutdown(): Promise<void> {
  settler.stop();
  await settler.flushNow().catch(() => undefined);
  ledger.flush();
  process.exit(0);
}
process.on('SIGINT', () => void shutdown());
process.on('SIGTERM', () => void shutdown());

