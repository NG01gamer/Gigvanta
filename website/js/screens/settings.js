// Settings (#/settings, ui-reference §5.22 without the app-only items): the account,
// password and email, which emails Gigvanta sends (#/settings/emails), private profile, hidden categories and when
// they're free (workers), verification
// (employers), blocked people, language, theme, download my data and delete account.
import { el, mount } from '../core/dom.js';
import { t, getLang, setLang } from '../core/i18n.js';
import { href, navigate } from '../core/router.js';
import { CATEGORIES, categoryLabel } from '../core/format.js';
import { AVAILABILITY_CODES, PARTS } from '../core/schedule.js';
import { weekdayFullNames, weekdayNames } from '../core/scheduleText.js';
import { errorMessage } from '../core/refusals.js';
import * as v from '../core/validate.js';
import { getTheme, setTheme, THEMES } from '../core/theme.js';
import { getMe, loadMe } from '../core/store.js';
import * as auth from '../api/auth.js';
import { updateProfile, updatePrivateDetails } from '../api/profiles.js';
import { blockedPeople, unblock } from '../api/blocks.js';
import { invalidateJobs } from '../api/jobs.js';
import { exportMyData, exportFileName, deleteMyAccount } from '../api/account.js';
import { GROUPS, getEmailSettings, setEmailSetting, isReservedAddress } from '../api/emailSettings.js';
import { myVerification, myStatus, removeOwnDocuments, folderOpen } from '../api/verification.js';
import { verificationOpen } from '../config.js';
import { avatar } from '../ui/avatar.js';
import { openDialog } from '../ui/dialog.js';
import { field } from '../ui/field.js';
import { toast } from '../ui/toast.js';
import { botCheck } from '../ui/botCheck.js';
import { themeChanged } from '../ui/shell.js';
import { empty } from '../ui/empty.js';
import { adultConfirm } from '../ui/adultConfirm.js';

let seq = 0;
const isAbort = (err) => err && err.name === 'AbortError';

/** An auth error while changing the password or email -> the sentence to show. */
function authProblem(err, { wrongKey }) {
  const text = `${(err && err.message) || ''} ${(err && err.code) || ''}`;
  if (err && err.status >= 400 && err.status < 500 && /invalid login|invalid_credentials|invalid_grant/i.test(text)) {
    return t(wrongKey);
  }
  if (/same_password|different from the old/i.test(text)) return t('settings.pw.same');
  if (/already (been )?registered|email_exists/i.test(text)) return t('settings.em.exists');
  if (/weak_password|Password should be/i.test(text)) return t('auth.err.shortPassword');
  const m = errorMessage(err, 'account');
  return t(m.key, m.params);
}

/** The signed-in account's id now: what a dialog acts for, and nothing else. */
const accountId = () => { const s = auth.getSession(); return s ? s.user.id : null; };

function passwordDialog() {
  const n = ++seq;
  const userId = accountId();
  const f = {
    current: field({ id: `pw-${n}-cur`, label: t('settings.pw.current'), type: 'password', autocomplete: 'current-password' }),
    next: field({ id: `pw-${n}-new`, label: t('settings.pw.new'), type: 'password', autocomplete: 'new-password' }),
    again: field({ id: `pw-${n}-again`, label: t('settings.pw.again'), type: 'password', autocomplete: 'new-password' }),
  };
  // Asking for the current password is a password sign-in, which Auth bot-checks like the sign-in form.
  const bot = botCheck();
  return openDialog({
    title: t('settings.changePassword'),
    body: el('div', { class: 'stack' }, el('p', {}, t('settings.pw.body')), f.current.root, f.next.root, f.again.root, bot.root),
    confirmLabel: t('settings.changePassword'),
    onConfirm: async () => {
      const cur = f.current.input.value;
      const next = f.next.input.value;
      if (!cur) return t('form.err.passwordRequired');
      const short = v.newPassword(next);
      if (short) return t(short.key);
      if (next !== f.again.input.value) return t('settings.pw.mismatch');
      if (next === cur) return t('settings.pw.same');
      const c = await bot.takeWhenReady();
      if (c.wait) return t('auth.check.wait');
      try {
        await auth.changePassword(cur, next, { captchaToken: c.token, userId });
        return null;
      } catch (err) {
        return authProblem(err, { wrongKey: 'settings.pw.wrong' });
      }
    },
  });
}

/** -> Promise<{email, pending} | null> */
async function emailDialog(current) {
  const n = ++seq;
  const userId = accountId();
  const f = {
    email: field({ id: `em-${n}-new`, label: t('settings.em.new'), type: 'email', autocomplete: 'email',
                   placeholder: t('settings.em.placeholder') }),
    password: field({ id: `em-${n}-pw`, label: t('settings.em.password'), type: 'password', autocomplete: 'current-password' }),
  };
  const bot = botCheck();
  let result = null;
  const ok = await openDialog({
    title: t('settings.changeEmail'),
    body: el('div', { class: 'stack' }, el('p', {}, t('settings.em.body')), f.email.root, f.password.root, bot.root),
    confirmLabel: t('settings.changeEmail'),
    onConfirm: async () => {
      const email = f.email.input.value.trim();
      const bad = v.email(email);
      if (bad) return t(bad.key);
      if (email.toLowerCase() === String(current || '').toLowerCase()) return t('settings.em.same');
      const password = f.password.input.value;
      if (!password) return t('form.err.passwordRequired');
      const c = await bot.takeWhenReady();
      if (c.wait) return t('auth.check.wait');
      try {
        const r = await auth.changeEmail(email, password, { captchaToken: c.token, userId });
        result = { email, pending: r.pending };
        return null;
      } catch (err) {
        return authProblem(err, { wrongKey: 'settings.em.wrong' });
      }
    },
  });
  return ok ? result : null;
}

/**
 * Delete account. An employer's own unsent ID files are removed first; files a
 * moderator is still to look at can't be, and the dialog says when they go
 * (`idsLocked`). Removing them never stands in the way of deleting the account:
 * whatever is left is deleted by the clean-up within a day.
 */
function deleteDialog({ employer = false, idsLocked = false } = {}) {
  const n = ++seq;
  const userId = accountId();
  const pw = field({ id: `del-${n}-pw`, label: t('settings.del.password'), type: 'password', autocomplete: 'current-password' });
  const word = field({ id: `del-${n}-word`, label: t('settings.del.confirm'), autocomplete: 'off' });
  word.input.setAttribute('autocapitalize', 'characters');
  word.input.setAttribute('spellcheck', 'false');
  return openDialog({
    title: t('settings.del.title'),
    body: el('div', { class: 'stack' }, el('p', {}, t('settings.del.body')),
      idsLocked ? el('p', { class: 'note' }, t('settings.del.idsLocked')) : null, pw.root, word.root),
    confirmLabel: t('settings.del.button'),
    danger: true,
    onConfirm: async () => {
      if (!pw.input.value) return t('form.err.passwordRequired');
      if (word.input.value.trim().toUpperCase() !== 'DELETE') return t('settings.del.confirmErr');
      if (employer && accountId() === userId) {
        try { await removeOwnDocuments(); } catch (err) { console.warn('could not remove the own ID files first', err); }
      }
      try {
        const answer = await deleteMyAccount(pw.input.value, { userId });
        return answer === 'deleted' ? null : t(`settings.del.${answer}`);
      } catch (err) {
        const m = errorMessage(err, 'account');
        return t(m.key, m.params);
      }
    },
  });
}

/** Saves the browser a file with `text`, named `name`. */
function saveFile(name, text) {
  const url = URL.createObjectURL(new Blob([text], { type: 'application/json' }));
  const a = el('a', { attrs: { href: url, download: name }, hidden: true });
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60000);
}

export async function render({ signal }) {
  let me = getMe();
  if (!me) {
    try { me = await loadMe(); } catch (err) { if (isAbort(err)) throw err; }
  }
  if (!me) {
    return el('section', { class: 'wrap screen' },
      empty({ title: t('error.screen'), level: 1, action: { label: t('form.retry'), href: '#/settings', retry: true } }));
  }
  let blocked = null;
  // Which emails this account gets, and the address they go to (null when either couldn't be read).
  let emailChoices = null;
  let emailFacts = null;
  // An employer's verification status line (null when it couldn't be read).
  let verificationStatus = null;
  const employer = me.role === 'employer';
  const keepGoing = (err) => { if (signal && signal.aborted) throw err; };
  await Promise.all([
    blockedPeople({ signal }).then((b) => { blocked = b; }, keepGoing),
    getEmailSettings({ signal }).then((c) => { emailChoices = c; }, keepGoing),
    auth.emailFacts({ signal }).then((f) => { emailFacts = f; }, keepGoing),
    employer ? myStatus({ signal, open: verificationOpen() }).then((r) => { verificationStatus = r.status; }, (err) => { if (signal && signal.aborted) throw err; })
      : null,
  ]);

  const n = ++seq;
  const worker = me.role === 'worker';
  const email = () => (auth.getSession() ? auth.getSession().user.email : me.email);

  function section(key, title, ...content) {
    const hid = `st-${n}-${key}`;
    return el('section', { class: `settings-section card settings-${key}`, attrs: { 'aria-labelledby': hid } },
      el('h2', { attrs: { id: hid } }, title), ...content);
  }
  const button = (label, onClick, cls = 'btn') => el('button', { class: cls, attrs: { type: 'button' }, on: { click: onClick } }, label);

  // Online account
  const account = section('account', t('settings.account'),
    el('p', { class: 'wrap-anywhere' }, t('settings.signedInAs', { email: email() })),
    el('div', { class: 'settings-actions' }, button(t('nav.signOut'), () => auth.signOut())));

  // Password
  const pwButton = button(t('settings.changePassword'), async () => {
    if (await passwordDialog()) toast(t('settings.pw.done'), 'success');
    pwButton.focus();
  });
  const password = section('password', t('settings.password'), el('p', {}, t('settings.passwordBody')),
    el('div', { class: 'settings-actions' }, pwButton));

  // Email
  const emailLine = el('p', { class: 'wrap-anywhere' }, t('settings.emailBody', { email: email() }));
  const emButton = button(t('settings.changeEmail'), async () => {
    const r = await emailDialog(email());
    if (r) {
      if (r.pending) toast(t('settings.em.pending', { email: r.email }), 'info');
      else {
        toast(t('settings.em.done', { email: r.email }), 'success');
        try { await loadMe(); } catch { /* the header shows the old address until the next load */ }
      }
      emailLine.textContent = t('settings.emailBody', { email: email() });
      account.querySelector('p').textContent = t('settings.signedInAs', { email: email() });
      // The emails go to the new address once it counts: read it again.
      try { emailFacts = await auth.emailFacts(); } catch { /* the old line stays until the next load */ }
      drawNotify();
    }
    emButton.focus();
  });
  const emailSection = section('email', t('settings.email'), emailLine, el('div', { class: 'settings-actions' }, emButton));

  // Emails from Gigvanta (#/settings/emails): one switch per group, saved at once.
  // An address no email can reach, or one never confirmed, gets a sentence instead.
  const owner = accountId();
  const notifyBody = el('div', { class: 'stack' });
  const groupLabel = (g) => t(g === 'applications'
    ? (employer ? 'settings.notifyEmails.applicationsEmployer' : 'settings.notifyEmails.applicationsWorker')
    : `settings.notifyEmails.${g}`);
  function notifySwitch(g) {
    const id = `st-${n}-notify-${g}`;
    const box = el('input', { attrs: { type: 'checkbox', id } });
    box.checked = emailChoices[g] !== 'off';
    box.addEventListener('change', async () => {
      const want = box.checked;
      box.disabled = true;
      try {
        await setEmailSetting(g, want ? 'on' : 'off', { asUser: owner });
        emailChoices = { ...emailChoices, [g]: want ? 'on' : 'off' };
        toast(t('settings.notifyEmails.saved'), 'success');
      } catch (err) {
        box.checked = !want;
        const m = errorMessage(err, 'generic');
        toast(t(m.key, m.params), 'danger');
      }
      box.disabled = false;
      box.focus();
    });
    return el('label', { class: 'switch', attrs: { for: id } }, box, el('span', {}, groupLabel(g)));
  }
  function drawNotify() {
    const lede = el('p', {}, t('settings.notifyEmails.lede'));
    if (!emailChoices || !emailFacts) {
      mount(notifyBody, el('p', { class: 'muted' }, t('settings.notifyEmails.loadError')));
    } else if (isReservedAddress(emailFacts.email)) {
      mount(notifyBody, [lede, el('p', { class: 'note' }, t('settings.notifyEmails.reserved', { email: emailFacts.email }))]);
    } else if (!emailFacts.proven) {
      mount(notifyBody, [lede, el('p', { class: 'note' }, t('settings.notifyEmails.unproven', { email: emailFacts.email }))]);
    } else {
      mount(notifyBody, [lede, el('p', {}, t('settings.notifyEmails.sendTo', { email: emailFacts.email })),
        ...GROUPS.map(notifySwitch),
        employer ? null : el('p', { class: 'alerts-where' }, t('settings.notifyEmails.alerts'), ' ',
          el('a', { attrs: { href: href('saved', {}, { tab: 'searches' }) } }, t('saved.tab.searches'))),
        el('p', { class: 'muted' }, t('settings.notifyEmails.quiet'))].filter(Boolean));
    }
  }
  drawNotify();
  const notifySection = section('notifyEmails', t('settings.notifyEmails.title'), notifyBody);
  notifySection.id = 'settings-emails';

  // Private profile (workers). Under 18 it is always on (the server refuses
  // turning it off, hint minor_private), so there is no switch, only why.
  // New profiles start private; an adult can turn it off here.
  let privateSection = null;
  if (worker) {
    const minor = typeof me.age === 'number' && me.age < 18;
    const id = `st-${n}-private-box`;
    if (minor) {
      privateSection = section('private', t('settings.private'),
        el('p', { class: 'private-status', attrs: { id: `${id}-status` } }, t('settings.privateStatusOn')),
        el('p', { class: 'note' }, t('settings.privateMinorLocked')));
    } else {
      const box = el('input', { attrs: { type: 'checkbox', id, 'aria-describedby': `${id}-body ${id}-new` } });
      box.checked = !!me.privateProfile;
      box.addEventListener('change', async () => {
        const want = box.checked;
        box.disabled = true;
        try {
          await updateProfile({ private_profile: want });
          toast(t(want ? 'settings.privateOn' : 'settings.privateOff'), 'success');
          try { me = (await loadMe()) || me; } catch { /* the name in the header follows on the next load */ }
        } catch (err) {
          box.checked = !want;
          const m = errorMessage(err, 'profile');
          toast(t(m.key, m.params), 'danger');
        }
        box.disabled = false;
        box.focus();
      });
      privateSection = section('private', t('settings.private'),
        el('label', { class: 'switch', attrs: { for: id } }, box, el('span', {}, t('settings.private'))),
        el('p', { class: 'muted', attrs: { id: `${id}-body` } }, t('settings.privateBody')),
        el('p', { class: 'muted', attrs: { id: `${id}-new` } }, t('settings.privateNewDefault')));
    }
  }

  // Hidden categories (workers)
  let hiddenSection = null;
  if (worker) {
    let hidden = new Set(me.hiddenCategories || []);
    const summary = el('p', { class: 'settings-summary', attrs: { 'aria-live': 'polite' } });
    const tags = el('div', { class: 'pills hidden-cats' });
    const drawSummary = () => {
      summary.textContent = hidden.size ? t('settings.hiddenCount', { count: hidden.size }) : t('settings.hiddenNone');
    };
    // A tap shows at once. Taps made while a save is on its way are saved right
    // after it, as one list, so none is lost; a failed save puts back what the
    // server has.
    let wanted = new Set(hidden);
    let saving = false;
    let again = false;
    const syncPressed = () => {
      for (const b of tags.querySelectorAll('[data-cat]')) b.setAttribute('aria-pressed', String(wanted.has(b.dataset.cat)));
    };
    async function save() {
      if (saving) { again = true; return; }
      saving = true;
      do {
        again = false;
        // Kept in the order of the fixed list, as the app stores them.
        const list = CATEGORIES.filter((x) => wanted.has(x));
        try {
          await updatePrivateDetails({ hidden_categories: list });
          hidden = new Set(list);
          invalidateJobs();
          // Find work filters with the profile in the store: read it before saying "saved".
          if (!again) {
            try { await loadMe(); } catch { /* Find work reads them again on the next load */ }
          }
        } catch (err) {
          wanted = new Set(hidden);
          again = false;
          syncPressed();
          const m = errorMessage(err, 'generic');
          toast(t(m.key, m.params), 'danger');
        }
      } while (again);
      saving = false;
      drawSummary();
    }
    const drawTags = () => mount(tags, CATEGORIES.map((c) => {
      const b = el('button', {
        class: 'pill', attrs: { type: 'button', 'aria-pressed': String(wanted.has(c)),
                                'aria-label': t('settings.hide', { category: categoryLabel(c) }), 'data-cat': c },
      }, categoryLabel(c));
      b.addEventListener('click', () => {
        if (wanted.has(c)) wanted.delete(c); else wanted.add(c);
        syncPressed();
        save();
      });
      return b;
    }));
    drawSummary();
    drawTags();
    hiddenSection = section('hidden', t('settings.hidden'), summary, el('p', { class: 'muted' }, t('settings.hiddenBody')), tags);
  }

  // When I'm free (workers): a week of mornings, afternoons and evenings. Only
  // its owner can read it; Find work's "Fits my week" uses it.
  let availabilitySection = null;
  if (worker) {
    let stored = Array.isArray(me.availability) ? me.availability : null;
    let wanted = new Set(stored || []);
    let saving = false;
    let again = false;
    const parts = Object.keys(PARTS);
    const days = weekdayNames(getLang());
    const fullDays = weekdayFullNames(getLang());
    let savedToast = null;
    const grid = el('table', { class: 'availability-grid' });
    const syncPressed = () => {
      for (const b of grid.querySelectorAll('[data-code]')) b.setAttribute('aria-pressed', String(wanted.has(b.dataset.code)));
    };
    // Taps made while a save is on its way are saved right after it, as one
    // list; a failed save puts back what the server has. Only the newest
    // "Saved." stays on screen, so a run of taps doesn't pile them over the grid.
    async function save() {
      if (saving) { again = true; return; }
      saving = true;
      let failed = false;
      let savedOne = false;
      do {
        again = false;
        const list = AVAILABILITY_CODES.filter((c) => wanted.has(c));
        try {
          await updatePrivateDetails({ availability: list });
          stored = list;
          savedOne = true;
        } catch (err) {
          failed = true;
          wanted = new Set(stored || []);
          again = false;
          syncPressed();
          const m = errorMessage(err, 'generic');
          toast(t(m.key, m.params), 'danger');
        }
      } while (again);
      saving = false;
      // Find work filters with the profile in the store: read it before saying
      // "saved", and also when a later save failed after an earlier one went through.
      if (savedOne) {
        try { await loadMe(); } catch { /* Find work reads it again on the next load */ }
      }
      if (!failed) {
        savedToast?.remove();
        savedToast = toast(t('settings.availability.saved'), 'success');
      }
    }
    const cell = (dayIndex, part) => {
      const code = AVAILABILITY_CODES[dayIndex * parts.length + parts.indexOf(part)];   // day by day, Monday first
      const b = el('button', {
        class: 'availability-toggle',
        attrs: { type: 'button', 'aria-pressed': String(wanted.has(code)), 'data-code': code,
                 'aria-label': `${fullDays[dayIndex]}, ${t(`settings.availability.${part}`)}` },
      }, el('span', { class: 'availability-mark', attrs: { 'aria-hidden': 'true' } }, '✓'));
      b.addEventListener('click', () => {
        if (wanted.has(code)) wanted.delete(code); else wanted.add(code);
        syncPressed();
        save();
      });
      return el('td', {}, b);
    };
    // "Mornings 6–12": the name over the hours, so narrow columns wrap between them, not inside a word.
    const columnHeader = (part) => {
      const text = t(`settings.availability.${part}`);
      const cut = text.lastIndexOf(' ');
      return el('th', { attrs: { scope: 'col' } }, cut < 0 ? text : [
        el('span', { class: 'availability-part' }, text.slice(0, cut)), ' ',
        el('span', { class: 'availability-hours' }, text.slice(cut + 1))]);
    };
    mount(grid, [
      el('thead', {}, el('tr', {},
        el('td', {}),
        ...parts.map(columnHeader))),
      el('tbody', {}, ...days.map((d, i) => el('tr', {},
        el('th', { attrs: { scope: 'row' } },
          el('span', { attrs: { 'aria-hidden': 'true' } }, d),
          el('span', { class: 'visually-hidden' }, fullDays[i])),
        ...parts.map((p) => cell(i, p))))),
    ]);
    availabilitySection = section('availability', t('settings.availability.title'),
      el('p', { class: 'muted' }, t('settings.availability.note')),
      el('div', { class: 'availability-wrap' }, grid));
  }

  // Blocked users
  const blockedBody = el('div', { class: 'blocked-body' });
  function drawBlocked({ focusAfter } = {}) {
    if (blocked === null) {
      mount(blockedBody, el('p', { class: 'muted' }, t('error.screen')));
      return;
    }
    if (!blocked.length) {
      mount(blockedBody, el('p', { class: 'muted' }, t('settings.blockedNone')));
      // The last Unblock button is gone: keep focus in the section, not on <body>.
      if (focusAfter !== undefined) blockedHeading.focus();
      return;
    }
    mount(blockedBody, [
      el('p', { class: 'muted' }, t('settings.blockedSome')),
      el('ul', { class: 'plain-list blocked-list' }, ...blocked.map((p, i) => {
        const name = p.name || t('notif.formerMember');
        const b = el('button', { class: 'btn btn-sm', attrs: { type: 'button', 'aria-label': t('settings.unblockName', { name }) } },
          t('profile.unblock'));
        b.addEventListener('click', async () => {
          if (b.getAttribute('aria-disabled') === 'true') return;
          b.setAttribute('aria-disabled', 'true');
          try {
            await unblock(p.id);
            blocked = blocked.filter((x) => x.id !== p.id);
            toast(t('profile.unblocked', { name }), 'success');
            drawBlocked({ focusAfter: i });
          } catch (err) {
            b.removeAttribute('aria-disabled');
            const m = errorMessage(err, 'generic');
            toast(t(m.key, m.params), 'danger');
          }
        });
        return el('li', { class: 'blocked-row' },
          avatar(name, p.color, 36),
          p.name ? el('a', { class: 'blocked-name', attrs: { href: href('profile', { id: p.id }) } }, name)
            : el('span', { class: 'blocked-name' }, name),
          b);
      })),
    ]);
    if (focusAfter !== undefined) {
      const rows = blockedBody.querySelectorAll('.blocked-row button');
      const target = rows[Math.min(focusAfter, rows.length - 1)] || blockedHeading;
      target.focus();
    }
  }
  const blockedSection = section('blocked', t('settings.blocked'), el('p', {}, t('settings.blockedBody')), blockedBody);
  const blockedHeading = blockedSection.querySelector('h2');
  blockedHeading.setAttribute('tabindex', '-1');
  drawBlocked();

  // Language
  const radioGroup = (name, legend, options, current, onPick) => el('fieldset', { class: 'choice-group' },
    el('legend', { class: 'visually-hidden' }, legend),
    ...options.map((o) => {
      const id = `st-${n}-${name}-${o.value}`;
      const input = el('input', { attrs: { type: 'radio', name: `st-${n}-${name}`, id, value: o.value } });
      input.checked = o.value === current;
      input.addEventListener('change', () => { if (input.checked) onPick(o.value); });
      return el('label', { class: 'radio-row', attrs: { for: id } }, input,
        el('span', o.lang ? { attrs: { lang: o.lang } } : {}, o.label));
    }));
  const language = section('language', t('settings.language'), el('p', { class: 'muted' }, t('settings.languageBody')),
    radioGroup('lang', t('settings.language'),
      [{ value: 'cs', label: 'Čeština', lang: 'cs' }, { value: 'en', label: 'English', lang: 'en' }],
      getLang(), (l) => { setLang(l); }));

  // Appearance
  const themeLabels = { system: t('app.themeSystem'), dark: t('app.themeDark'), light: t('app.themeLight') };
  const appearance = section('appearance', t('settings.appearance'),
    el('h3', { class: 'field-label' }, t('settings.theme')),
    el('p', { class: 'muted' }, t('settings.themeBody')),
    radioGroup('theme', t('settings.theme'), THEMES.map((th) => ({ value: th, label: themeLabels[th] })), getTheme(),
      (th) => { setTheme(th); themeChanged(); }));

  // Download my data
  const dlButton = el('button', { class: 'btn', attrs: { type: 'button' } }, t('settings.download'));
  dlButton.addEventListener('click', async () => {
    if (dlButton.getAttribute('aria-disabled') === 'true') return;
    dlButton.setAttribute('aria-disabled', 'true');
    dlButton.setAttribute('aria-busy', 'true');
    dlButton.textContent = t('settings.preparing');
    const owner = accountId();
    try {
      const data = await exportMyData({ userId: owner });
      // Only into the browser of the account it is for: if this tab signed out or
      // in as someone else meanwhile, the data is dropped and nothing is said.
      if (owner && accountId() === owner) {
        saveFile(exportFileName(), JSON.stringify(data, null, 2));
        toast(t('settings.dataDone'), 'success');
      }
    } catch (err) {
      const m = errorMessage(err, 'generic');
      if (accountId() === owner) {
        toast(err && (err.status === 0 || err.status === 401) ? t(m.key) : t('settings.dataError'), 'danger');
      }
    }
    dlButton.removeAttribute('aria-disabled');
    dlButton.removeAttribute('aria-busy');
    dlButton.textContent = t('settings.download');
  });
  const download = section('data', t('settings.data'), el('p', {}, t('settings.dataBody')),
    el('div', { class: 'settings-actions' }, dlButton));

  // Verification (employers)
  let verificationSection = null;
  if (employer) {
    const s = verificationStatus;
    const ask = !s || ['unverified', 'rejected', 'expired'].includes(s.state);
    // While requests can't be sent yet, there is nothing to ask for or upload: the status and a note.
    const closed = (ask || s.state === 'renamed') && !verificationOpen();
    verificationSection = section('verification', t('verify.title'),
      el('p', {}, t('verify.settingsBody')),
      s && !(closed && s.state === 'unverified') ? el('p', { class: 'verify-status' },
        el('span', { class: s.state === 'verified' ? 'badge badge-verified' : '' }, t(s.key, s.params))) : null,
      closed ? el('p', { class: 'note' }, t('verify.closed'))
        : el('div', { class: 'settings-actions' },
          el('a', { class: 'btn', attrs: { href: href('verification') } }, t(ask ? 'verify.open' : 'verify.view'))));
  }

  // Delete account
  const delButton = button(t('settings.del.button'), async () => {
    // Read again now: a request may have been sent from another tab meanwhile.
    let idsLocked = false;
    if (employer) {
      try {
        const row = await myVerification();
        idsLocked = !folderOpen(row) && row.kind === 'person';
      } catch (err) { console.warn('could not read the verification state', err); }
    }
    if (await deleteDialog({ employer, idsLocked })) {
      toast(t('settings.del.done'), 'success');
      navigate('#/', { replace: true });
    } else if (delButton.isConnected) delButton.focus();
  }, 'btn btn-danger');
  const del = section('delete', t('settings.delete'), el('p', {}, t('settings.deleteBody')),
    el('div', { class: 'settings-actions' }, delButton));

  return el('section', { class: 'wrap screen settings-screen' },
    el('h1', { attrs: { tabindex: '-1' } }, t('settings.title')),
    el('div', { class: 'settings-list' },
      employer ? adultConfirm() : null,
      account, password, emailSection, notifySection, privateSection, hiddenSection, availabilitySection,
      verificationSection, blockedSection, language, appearance,
      download, del));
}
