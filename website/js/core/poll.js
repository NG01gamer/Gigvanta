// Polling, because the server has no realtime. It only runs while the page is
// visible, runs once at once when the page becomes visible again, and backs
// off ×2 per failure up to 5 minutes; a success goes back to the interval.
//
// Nothing here touches document or window at import time (node --test imports it).

const MAX_DELAY = 300000;

/** startPoll(fn, intervalMs, {immediate = true}) -> stop() */
export function startPoll(fn, intervalMs, { immediate = true } = {}) {
  const doc = globalThis.document;
  const visible = () => !doc || doc.visibilityState === 'visible';
  let delay = intervalMs;
  let timer = null;
  let running = false;
  let stopped = false;

  const cancel = () => { if (timer !== null) { clearTimeout(timer); timer = null; } };
  const schedule = () => {
    if (stopped || running || timer !== null || !visible()) return;
    timer = setTimeout(run, delay);
  };

  async function run() {
    timer = null;
    if (stopped || running || !visible()) return;
    running = true;
    try {
      await fn();
      delay = intervalMs;
    } catch {
      delay = Math.min(delay * 2, MAX_DELAY);
    }
    running = false;
    schedule();
  }

  const onVisibility = () => {
    if (visible()) { cancel(); run(); } else cancel();
  };
  if (doc && doc.addEventListener) doc.addEventListener('visibilitychange', onVisibility);

  if (immediate) run();
  else schedule();

  return function stop() {
    stopped = true;
    cancel();
    if (doc && doc.removeEventListener) doc.removeEventListener('visibilitychange', onVisibility);
  };
}
