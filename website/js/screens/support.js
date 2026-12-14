// Help and support (#/support): a private question to Gigvanta's team, signed in
// or not. Signed out, the form asks for an email address to answer to and runs
// the bot check; signed in, the answer comes as a notice, and the person's own
// requests and the replies are listed under the form.
// The server keeps requests where only Gigvanta's admins (and moderators, for
// safety questions) read them (20261229000200_support.sql).
import { el, mount } from '../core/dom.js';
import { t, getLang } from '../core/i18n.js';
import { href } from '../core/router.js';
import { dateTimeText } from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import { readConfig, DEFAULT_REPO } from '../config.js';
import * as auth from '../api/auth.js';
import { SUPPORT_TOPICS, SUPPORT_MAX, SUPPORT_EMAIL_MAX, supportProblem, sendSupport, mySupportRequests }
  from '../api/support.js';
import { field, focusFirstError } from '../ui/field.js';
import { botCheck } from '../ui/botCheck.js';
import { empty } from '../ui/empty.js';
import { formError, submitButton, form } from '../ui/authForm.js';

/** A topic picked by ?topic=… (a link from the suspension notice or verification), when it is one. */
export function topicFrom(query) {
  const v = query && typeof query.get === 'function' ? query.get('topic') : null;
  return SUPPORT_TOPICS.includes(v) ? v : '';
}

/** One of the person's own requests, with the replies under it. */
export function requestItem(r) {
  const replies = Array.isArray(r.replies) ? r.replies : [];
  return el('article', { class: 'card support-item' },
    el('div', { class: 'support-item-head' },
      el('h3', {}, t(`support.topic.${r.topic}`)),
      el('span', { class: `badge${r.state === 'done' ? ' badge-closed' : ' badge-new'}` },
        t(r.state === 'done' ? 'support.mine.done' : 'support.mine.open'))),
    el('p', { class: 'muted small' }, t('support.mine.sent', { when: dateTimeText(r.created_at) })),
    el('p', { class: 'prewrap wrap-anywhere' }, String(r.message || '')),
    replies.length
      ? el('ul', { class: 'support-replies' }, ...replies.map((x) => el('li', {},
        el('p', { class: 'small' }, el('strong', {}, t('support.mine.reply')), ' · ', dateTimeText(x.created_at)),
        el('p', { class: 'prewrap wrap-anywhere' }, String(x.body || '')))))
      : el('p', { class: 'muted small' }, t('support.mine.noReply')));
}

export async function render({ query, signal } = {}) {
  const signedIn = !!auth.getSession();
  let repo = null;
  try { repo = readConfig().repo; } catch { /* the default */ }

  const slot = el('div', { class: 'support-form' });
  const mine = el('div', { class: 'support-mine' });

  function drawForm(keep = {}) {
    const topic = field({ id: 'support-topic', label: t('support.topicLabel'), type: 'select', required: true,
                          placeholder: t('support.topicPick'), value: keep.topic ?? topicFrom(query),
                          options: SUPPORT_TOPICS.map((k) => [k, t(`support.topic.${k}`)]) });
    const message = field({ id: 'support-message', label: t('support.message'), hint: t('support.messageHint'),
                            type: 'textarea', required: true, maxLength: SUPPORT_MAX, counter: true,
                            value: keep.message });
    const email = signedIn ? null : field({ id: 'support-email', label: t('support.email'), hint: t('support.emailHint'),
                                            type: 'email', autocomplete: 'email', required: true,
                                            maxLength: SUPPORT_EMAIL_MAX, value: keep.email });
    // A field people never see; a bot that fills it in is answered as if sent.
    const trap = el('input', { class: 'input', attrs: { id: 'support-website', name: 'website', type: 'text',
                                                         tabindex: '-1', autocomplete: 'off' } });
    const trapBox = el('div', { class: 'support-hp', attrs: { 'aria-hidden': 'true' } },
      el('label', { attrs: { for: 'support-website' } }, 'Website'), trap);
    const bot = signedIn ? null : botCheck();
    const error = formError();
    const submit = submitButton(t('support.send'));
    const fields = [topic, message, email].filter(Boolean);
    let busy = false;

    async function onSubmit() {
      if (busy) return;
      error.clear();
      for (const f of fields) f.setError(null);
      const values = { topic: topic.input.value, message: message.input.value, email: email ? email.input.value : '' };
      const problem = supportProblem({ ...values, signedIn });
      if (problem) {
        const f = { topic, message, email }[problem.field];
        f.setError(t(problem.key));
        focusFirstError(fields);
        return;
      }
      busy = true;
      submit.busy();
      try {
        let captchaToken = null;
        if (bot) {
          const c = await bot.takeWhenReady();
          if (c.wait) { error.show(t('auth.check.wait')); return; }
          captchaToken = c.token;
        }
        await sendSupport({ ...values, captchaToken, lang: getLang(), website: trap.value });
        drawSent(values);
      } catch (err) {
        const m = errorMessage(err, 'support');
        error.show(t(m.key, m.params));
      } finally {
        busy = false;
        submit.done();
      }
    }

    mount(slot, form(onSubmit, topic.root, message.root, email ? email.root : null, trapBox,
      el('p', { class: 'muted small' }, t(signedIn ? 'support.privacyNoteSignedIn' : 'support.privacyNote'), ' ',
        el('a', { attrs: { href: href('privacy') } }, t('support.privacyLink'))),
      bot ? bot.root : null, error.node, submit.node));
  }

  function drawSent(values) {
    const again = el('button', { class: 'btn', attrs: { type: 'button' } }, t('support.another'));
    again.addEventListener('click', () => drawForm({}));
    const done = el('div', { class: 'note support-sent', attrs: { role: 'status', tabindex: '-1' } },
      el('h2', {}, t('support.sent.title')),
      el('p', {}, signedIn ? t('support.sent.signedIn') : t('support.sent.signedOut', { email: values.email.trim() })),
      again);
    mount(slot, done);
    done.focus();
    if (signedIn) loadMine();
  }

  async function loadMine() {
    if (!signedIn) return;
    try {
      const rows = await mySupportRequests({ signal });
      mount(mine, [
        el('h2', {}, t('support.mine.title')),
        rows.length ? el('ul', { class: 'stack support-list' }, ...rows.map((r) => el('li', {}, requestItem(r))))
          : empty({ title: t('support.mine.empty'), level: 3 }),
      ]);
    } catch (err) {
      if (signal && signal.aborted) return;
      mount(mine, el('p', { class: 'muted' }, t('support.mine.loadError')));
    }
  }

  drawForm();
  await loadMine();

  return el('section', { class: 'wrap screen doc support' },
    el('h1', { attrs: { tabindex: '-1' } }, t('support.title')),
    el('p', { class: 'lede' }, t('support.lede')),
    el('p', { class: 'note note-warning' }, t('support.danger'), ' ',
      el('a', { attrs: { href: '#/guide' } }, t('support.dangerLink'))),
    slot,
    mine,
    el('p', { class: 'muted small support-code' }, t('support.codeBugs'), ' ',
      el('a', { attrs: { href: `https://github.com/${repo || DEFAULT_REPO}/issues`, rel: 'noopener' } },
        t('support.codeBugsLink'))));
}
