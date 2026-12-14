// Create account (#/sign-up). Behind SIGNUP_OPEN: until the owner opens it, the
// screen only says that it opens soon and links to sign in. A worker is told that
// new profiles start private. A suspended account's sign-up (api/auth.js) is
// signed out and told whom to contact.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { navigate, href, safeNext } from '../core/router.js';
import * as validate from '../core/validate.js';
import { pragueYear } from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import { loadMe } from '../core/store.js';
import { signupOpen } from '../config.js';
import { signupUtm, forgetUtm, tabStorage } from '../core/utm.js';
import * as auth from '../api/auth.js';
import { field, focusFirstError } from '../ui/field.js';
import { botCheck } from '../ui/botCheck.js';
import { authPage, formError, submitButton, check, form } from '../ui/authForm.js';

const side = (role) => ({ title: t(`auth.side.${role}.title`), body: t(`auth.side.${role}.body`) });

function closed() {
  return el('section', { class: 'wrap screen' },
    el('div', { class: 'text-col stack' },
      el('h1', { attrs: { tabindex: '-1' } }, t('auth.signUp.title')),
      el('p', {}, t('auth.signupClosed')),
      el('p', {}, el('a', { class: 'btn btn-primary', attrs: { href: '#/sign-in' } }, t('auth.signInLink')))));
}

function roleChoice(onChange, start) {
  const option = (value, checked) => {
    const input = el('input', { attrs: { type: 'radio', name: 'su-role', value, id: `su-role-${value}`, checked } });
    input.addEventListener('change', () => { if (input.checked) onChange(value); });
    return el('label', { class: 'choice', attrs: { for: `su-role-${value}` } }, input, el('span', {}, t(`auth.role.${value}`)));
  };
  return el('fieldset', { class: 'choice-group' },
    el('legend', { class: 'field-label' }, t('auth.role')),
    el('div', { class: 'choice-row' }, option('worker', start === 'worker'), option('employer', start === 'employer')));
}

// #/sign-up?role=employer (Post a job while signed out) starts on the employer
// form; `next` is kept for the "Sign in" link.
export async function render({ query } = {}) {
  if (!signupOpen()) return closed();
  const start = query && query.get('role') === 'employer' ? 'employer' : 'worker';
  const next = query ? safeNext(query.get('next')) : null;
  let role = 'worker';
  const name = field({ id: 'su-name', label: t('auth.fullName'), placeholder: t('auth.fullNamePlaceholder'),
                       autocomplete: 'name', maxLength: 100, required: true });
  const nameLabel = name.root.querySelector('label');
  const email = field({ id: 'su-email', label: t('auth.email'), type: 'email', autocomplete: 'email', required: true });
  const password = field({ id: 'su-password', label: t('auth.password'), type: 'password',
                           placeholder: t('auth.newPasswordPlaceholder'), autocomplete: 'new-password', required: true });
  // Workers and employers both give it: employers must be 18 or over. The
  // example year is one the chosen role may enter (17 for a worker, 30 for an employer).
  const yearHint = (r) => t('auth.birthYearHint', { year: String(pragueYear() - (r === 'worker' ? 18 : 30)) });
  const year = field({ id: 'su-year', label: t('auth.birthYear'), hint: yearHint('worker'),
                       autocomplete: 'bday-year', maxLength: 4, required: true });
  year.input.setAttribute('inputmode', 'numeric');
  const yearHintEl = year.root.querySelector('.field-hint');
  const yearNote = el('p', { class: 'field-hint' }, t('auth.birthYearNote'));
  const yearSlot = el('div', { class: 'field-slot' }, year.root, yearNote);
  const notice = el('p', { class: 'muted small' }, t('auth.notice.worker'));
  // Workers' profiles start private (Settings has the switch).
  const privateNote = el('p', { class: 'field-hint signup-private' }, t('signup.privateNote'));
  const bot = botCheck();
  const error = formError();
  const submit = submitButton(t('auth.signUp.button'), t('auth.signUp.busy'));
  let busy = false;
  let pageApi = null;

  function setRole(r) {
    role = r;
    const worker = r === 'worker';
    nameLabel.textContent = t(worker ? 'auth.fullName' : 'auth.orgName');
    name.input.placeholder = t(worker ? 'auth.fullNamePlaceholder' : 'auth.orgNamePlaceholder');
    name.input.autocomplete = worker ? 'name' : 'organization';
    year.setError(null);
    yearHintEl.textContent = yearHint(r);
    yearNote.textContent = t(worker ? 'auth.birthYearNote' : 'auth.birthYearNoteEmployer');
    notice.textContent = t(`auth.notice.${r}`);
    privateNote.hidden = !worker;
    if (pageApi) pageApi.setSide(side(r));
  }

  async function onSubmit() {
    if (busy) return;
    error.clear();
    const fields = [name, email, password, year];
    const ok = [
      check(name, validate.fullName(name.input.value)),
      check(email, validate.email(email.input.value)),
      check(password, validate.newPassword(password.input.value)),
      check(year, validate.birthYear(year.input.value, role)),
    ];
    if (ok.includes(false)) { focusFirstError(fields); return; }
    busy = true;
    submit.busy();
    const address = email.input.value.trim();
    // What was checked is what goes, even if a field changes while the bot check finishes.
    const details = { email: address, password: password.input.value, fullName: name.input.value, role,
                      birthYear: year.input.value.trim() };
    try {
      const c = await bot.takeWhenReady();
      if (c.wait) { error.show(t('auth.check.wait')); return; }
      const r = await auth.signUp({ ...details, captchaToken: c.token, attribution: signupUtm(tabStorage()) });
      // The account is made: the campaign link isn't kept any longer.
      forgetUtm(tabStorage());
      if (r.needsConfirmation) {
        const done = el('div', { class: 'auth-done' },
          el('p', { class: 'success', attrs: { role: 'status' } }, t('auth.checkEmail', { email: address })),
          el('p', {}, el('a', { class: 'btn btn-primary', attrs: { href: '#/sign-in' } }, t('auth.signInLink'))));
        content.replaceWith(done);
        return;
      }
      try { await loadMe(); } catch (err) { console.warn('could not load the signed-in profile', err); }
      navigate('#/jobs', { replace: true });
    } catch (err) {
      const m = errorMessage(err, 'auth');
      error.show(t(m.key, m.params));
    } finally {
      busy = false;
      submit.done();
    }
  }

  const content = form(onSubmit,
    roleChoice(setRole, start),
    name.root, email.root, password.root, yearSlot,
    privateNote,
    notice,
    el('p', { class: 'small' }, el('a', { attrs: { href: '#/privacy' } }, t('auth.privacyLink'))),
    el('p', { class: 'muted small' }, t('auth.payments')),
    bot.root,
    error.node,
    submit.node,
    el('p', { class: 'auth-switch' }, `${t('auth.haveAccount')} `, el('a', { attrs: { href: next ? href('signIn', {}, { next }) : '#/sign-in' } }, t('auth.signInLink'))));
  pageApi = authPage({ title: t('auth.signUp.title'), side: side('worker'), content });
  if (start === 'employer') setRole('employer');
  return pageApi.page;
}
