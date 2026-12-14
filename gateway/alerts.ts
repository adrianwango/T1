import type { GatewayConfig } from './config';

/** Telegram notifier. A no-op unless TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID are set. */
export class Alerts {
  constructor(private readonly cfg: GatewayConfig['telegram']) {}

  get enabled(): boolean {
    return Boolean(this.cfg.token && this.cfg.chatId);
  }

  async send(text: string): Promise<void> {
    if (!this.enabled) return;
    try {
      await fetch(`https://api.telegram.org/bot${this.cfg.token}/sendMessage`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ chat_id: this.cfg.chatId, text }),
      });
    } catch (err) {
      // Never log the URL: it contains the bot token.
      console.warn('telegram alert failed:', err instanceof Error ? err.message : 'unknown error');
    }
  }
}
