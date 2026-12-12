// The metrics collector: once a day, the views, likes, comments and shares of
// every ad published in the last 60 days, from each platform's official API,
// into marketing_metrics; and each account's state into marketing_accounts
// (connected, not_connected, or error with the reason). Only reads from the
// platforms; it never posts.
//
//   node worker/metrics.mjs
import { fileURLToPath } from 'node:url';
import { CONNECTORS } from './platforms/index.mjs';
import { logEvent, redact, restFromEnv } from './rest.mjs';

export const WINDOW_DAYS = 60;

export async function collectMetrics({ rest, env = process.env, connectors = CONNECTORS, now = () => new Date(), log = console.log, fetchImpl = fetch } = {}) {
  const since = new Date(now().getTime() - WINDOW_DAYS * 86400000).toISOString();
  const ads = await rest.select('marketing_ads', { select: 'id,platform,post_id,format,lang,published_at', status: 'eq.published',
    post_id: 'not.is.null', published_at: `gte.${since}`, order: 'published_at.desc', limit: 500 });
  const result = { rows: 0, errors: 0, accounts: {} };
  for (const [platform, connector] of Object.entries(connectors)) {
    const patch = { last_checked_at: now().toISOString() };
    if (!connector.configured(env)) {
      result.accounts[platform] = 'not_connected';
      await rest.update('marketing_accounts', { platform: `eq.${platform}` }, { ...patch, status: 'not_connected', last_error: null });
      continue;
    }
    let state = 'connected';
    let lastError = null;
    try {
      await connector.verify({ env, fetchImpl });
    } catch (e) {
      state = 'error';
      lastError = redact(e.message, env);
    }
    if (state === 'connected') {
      for (const ad of (ads || []).filter((a) => a.platform === platform)) {
        try {
          const m = await connector.metrics({ ad, env, fetchImpl });
          if (!m || m.skipped) continue;
          await rest.insert('marketing_metrics', { ad_id: ad.id, platform, views: m.views ?? null, likes: m.likes ?? null,
            comments: m.comments ?? null, shares: m.shares ?? null, clicks: m.clicks ?? null }, { returning: false });
          result.rows++;
        } catch (e) {
          result.errors++;
          lastError = redact(e.message, env);
          log(`${platform} ${ad.id}: ${lastError}`);
        }
      }
    }
    result.accounts[platform] = state;
    await rest.update('marketing_accounts', { platform: `eq.${platform}` }, { ...patch, status: state, last_error: lastError });
  }
  await logEvent(rest, { source: 'metrics', kind: 'metrics_collected', details: { rows: result.rows, errors: result.errors, accounts: result.accounts } }, log);
  return result;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const rest = restFromEnv();
  if (!rest) {
    console.log('SUPABASE_URL and SUPABASE_SERVICE_KEY are not set: no metrics to collect.');
    process.exit(0);
  }
  collectMetrics({ rest }).then((r) => console.log(`${r.rows} metric rows, ${r.errors} errors`, r.accounts),
    (e) => { console.error(redact(e.message)); process.exit(1); });
}
