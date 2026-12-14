import type { FlowCapAgent } from './client';

/**
 * Framework-neutral tool definitions for the FlowCap gateway. The same objects plug into
 * LangChain (`new DynamicStructuredTool({ name, description, schema, func })`) and MCP servers
 * (`server.tool(name, description, inputSchema, handler)`) without this package depending on either.
 */
export interface FlowCapTool {
  name: string;
  description: string;
  /** JSON Schema for the tool input. */
  inputSchema: Record<string, unknown>;
  handler: (input: Record<string, unknown>) => Promise<string>;
}

export function flowCapTools(agent: FlowCapAgent, gatewayUrl: string): FlowCapTool[] {
  const base = gatewayUrl.replace(/\/+$/, '');

  async function call(path: string, body: unknown): Promise<string> {
    const res = await agent.fetch(`${base}${path}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(body),
    });
    const text = await res.text();
    if (!res.ok) return `FlowCap gateway error ${res.status}: ${text.slice(0, 500)}`;
    return text;
  }

  return [
    {
      name: 'flowcap_llm_chat',
      description: 'Call an LLM through the FlowCap gateway. Paid per call in USDC from the agent budget.',
      inputSchema: {
        type: 'object',
        properties: {
          model: { type: 'string', description: 'OpenRouter model id, optional' },
          messages: {
            type: 'array',
            items: {
              type: 'object',
              properties: { role: { type: 'string' }, content: { type: 'string' } },
              required: ['role', 'content'],
            },
          },
          max_tokens: { type: 'number' },
        },
        required: ['messages'],
      },
      handler: (input) => call('/v1/llm/chat', input),
    },
    {
      name: 'flowcap_web_search',
      description: 'Search the web through the FlowCap gateway. Paid per call in USDC.',
      inputSchema: {
        type: 'object',
        properties: { query: { type: 'string' }, max_results: { type: 'number' } },
        required: ['query'],
      },
      handler: (input) => call('/v1/search', input),
    },
    {
      name: 'flowcap_web_scrape',
      description: 'Fetch a web page as markdown through the FlowCap gateway. Paid per call in USDC.',
      inputSchema: {
        type: 'object',
        properties: { url: { type: 'string' } },
        required: ['url'],
      },
      handler: (input) => call('/v1/scrape', input),
    },
    {
      name: 'flowcap_budget',
      description: 'Report how much of the daily and velocity budget this agent has used (USDC, 6 decimals).',
      inputSchema: { type: 'object', properties: {} },
      handler: async () => {
        const u = await agent.usage();
        return JSON.stringify(
          {
            dailyUsed: u.dailyUsed.toString(),
            velocityUsed: u.velocityUsed.toString(),
            velocityTxUsed: u.velocityTxUsed.toString(),
            sandboxUsed: u.sandboxUsed.toString(),
            totalSpent: u.totalSpent.toString(),
            tripped: u.tripped,
            revoked: u.revoked,
          },
          null,
          2,
        );
      },
    },
  ];
}
