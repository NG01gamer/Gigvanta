// What job cards need to know about the person looking: saved jobs, their
// applications, the jobs they reported and hid, and the Save and Apply actions.
// Used by Find work, the job page's similar jobs and profiles.
import { t } from '../core/i18n.js';
import { lastDay, pragueToday } from '../core/schedule.js';
import { getMe } from '../core/store.js';
import { errorMessage } from '../core/refusals.js';
import { getSession } from '../api/auth.js';
import { savedJobIds, setSaved } from '../api/saved.js';
import { myStatusByJob as loadStatusByJob } from '../api/applications.js';
import { myReportedIds } from '../api/reports.js';
import { invalidateJobs } from '../api/jobs.js';
import { openApplyDialog } from './applyDialog.js';
import { toast } from './toast.js';

const quiet = (p, fallback) => p.catch((err) => {
  if (err && err.name === 'AbortError') throw err;
  console.warn('could not load', err);
  return fallback;
});

/**
 * cardContext({signal}) -> {signedIn, me, isWorker, hidden, reportedIds, savedIds, myStatusByJob,
 *   canSave, canApply, onToggleSave, onApply}
 * onChange() is called after a save or an application, so the screen can redraw.
 */
export async function cardContext({ signal, onChange = () => {} } = {}) {
  const signedIn = !!getSession();
  const me = signedIn ? getMe() : null;
  const isWorker = !!(me && me.role === 'worker');
  const [savedIds, myStatusByJob, reportedIds] = await Promise.all([
    isWorker ? quiet(savedJobIds({ signal }), new Set()) : new Set(),
    isWorker ? quiet(loadStatusByJob({ signal }), new Map()) : new Map(),
    signedIn ? quiet(myReportedIds('job', { signal }), new Set()) : new Set(),
  ]);
  const ctx = {
    signedIn, me, isWorker,
    hidden: new Set(me ? me.hiddenCategories : []),
    reportedIds, savedIds, myStatusByJob,
    canSave: isWorker,
    // Signed out, Apply leads to sign-in; employers can't apply.
    canApply: !signedIn || isWorker,
    async onToggleSave(job, next) {
      try {
        await setSaved(job.id, next);
        if (next) savedIds.add(job.id); else savedIds.delete(job.id);
      } catch (err) {
        const m = errorMessage(err, 'save');
        toast(t(m.key, m.params), 'danger');
        throw err;
      }
    },
    async onApply(job) {
      const app = await openApplyDialog(job);
      if (!app) return false;
      myStatusByJob.set(job.id, app.status || 'pending');
      invalidateJobs();
      toast(t('apply.sent'), 'success');
      onChange();
      return true;
    },
  };
  return ctx;
}

/**
 * The jobs this person should see in a list: no hidden categories, nothing they
 * reported, and nothing whose last day has passed in Prague (the server closes
 * those at night).
 */
export function visibleJobs(jobs, ctx, today = pragueToday()) {
  return jobs.filter((j) => {
    if (ctx.hidden.has(j.category) || ctx.reportedIds.has(j.id)) return false;
    const last = lastDay(j);
    return !(last && last < today);
  });
}
