import type { GatewayConfig, RouteDef } from './config';

export class UpstreamError extends Error {
  constructor(message: string, readonly status: number) {
    super(message);
  }
}

const MAX_TOKENS_CAP = 1024;

function isHttpUrl(value: unknown): value is string {
  if (typeof value !== 'string') return false;
  try {
    const u = new URL(value);
    return u.protocol === 'http:' || u.protocol === 'https:';
  } catch {
    return false;
  }
}

async function postJson(url: string, key: string, body: unknown): Promise<unknown> {
  const res = await fetch(url, {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: `Bearer ${key}` },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(45_000),
  });
  const text = await res.text();
  if (!res.ok) throw new UpstreamError(`Upstream ${res.status}: ${text.slice(0, 300)}`, 502);
  return JSON.parse(text) as unknown;
}

/** Validates the request body BEFORE any payment is accepted, so users never pay for a malformed call. */
export function validateInput(route: RouteDef['id'], input: unknown): string | null {
  const o = (input ?? {}) as Record<string, unknown>;
  if (route === 'llm') {
    if (!Array.isArray(o.messages) || o.messages.length === 0) return 'messages must be a non-empty array';
    const ok = o.messages.every(
      (m) => m && typeof (m as Record<string, unknown>).role === 'string' && typeof (m as Record<string, unknown>).content === 'string',
    );
    return ok ? null : 'each message needs string role and content';
  }
  if (route === 'search') return typeof o.query === 'string' && o.query.trim() ? null : 'query is required';
  return isHttpUrl(o.url) ? null : 'url must be an http(s) URL';
}

export function providerConfigured(route: RouteDef['id'], cfg: GatewayConfig): boolean {
  if (cfg.mock) return true;
  if (route === 'llm') return Boolean(cfg.providers.openrouter);
  if (route === 'search') return Boolean(cfg.providers.tavily);
  return Boolean(cfg.providers.firecrawl);
}

export async function callUpstream(route: RouteDef['id'], input: unknown, cfg: GatewayConfig): Promise<unknown> {
  const o = input as Record<string, unknown>;
  if (cfg.mock) return mockResponse(route, o);

  if (route === 'llm') {
    return postJson('https://openrouter.ai/api/v1/chat/completions', cfg.providers.openrouter as string, {
      model: typeof o.model === 'string' ? o.model : cfg.llmModel,
      messages: o.messages,
      max_tokens: Math.min(Number(o.max_tokens ?? 512), MAX_TOKENS_CAP),
    });
  }
  if (route === 'search') {
    return postJson('https://api.tavily.com/search', cfg.providers.tavily as string, {
      query: o.query,
      max_results: Math.min(Number(o.max_results ?? 5), 10),
    });
  }
  return postJson('https://api.firecrawl.dev/v1/scrape', cfg.providers.firecrawl as string, {
    url: o.url,
    formats: ['markdown'],
  });
}

function mockResponse(route: RouteDef['id'], o: Record<string, unknown>): unknown {
  if (route === 'llm') {
    return { mock: true, choices: [{ message: { role: 'assistant', content: 'Mock reply from the FlowCap gateway.' } }] };
  }
  if (route === 'search') {
    return { mock: true, query: o.query, results: [{ title: 'FlowCap mock result', url: 'https://example.com', content: 'Mock search content.' }] };
  }
  return { mock: true, url: o.url, data: { markdown: '# Mock page\n\nMock scrape content.' } };
}
