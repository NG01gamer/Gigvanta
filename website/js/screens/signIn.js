// Sign in (#/sign-in?next=<hash>). After signing in it goes to `next`, or to Find work.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { navigate, safeNext, href, parseRoute } from '../core/router.js';
import * as validate from '../core/validate.js';
import { errorMessage } from '../core/refusals.js';
import { loadMe } from '../core/store.js';
import { signupOpen } from '../config.js';
import * as auth from '../api/auth.js';
import { field, focusFirstError } from '../ui/field.js';
import { botCheck } from '../ui/botCheck.js';
import { authPage, brandSide, formError, submitButton, check, form } from '../ui/authForm.js';

// Coming from an employer's screen (Post a job, My jobs, Verification), "Create one"
// opens the employer sign-up.
const EMPLOYER_ROUTES = new Set(['postJob', 'myJobs', 'verification']);
function signUpHref(next) {
  if (!EMPLOYER_ROUTES.has(parseRoute(next).name)) return '#/sign-up';
  return href('signUp', {}, { role: 'employer', next });
}

export async function render({ query }) {
  const next = safeNext(query.get('next')) || '#/jobs';
  const email = field({ id: 'si-email', label: t('auth.email'), type: 'email', autocomplete: 'email', required: true });
  const password = field({ id: 'si-password', label: t('auth.password'), type: 'password',
                           placeholder: t('auth.passwordPlaceholder'), autocomplete: 'current-password', required: true });
  const bot = botCheck();
  const error = formError();
  const submit = submitButton(t('auth.signIn.button'), t('auth.signIn.busy'));
  let busy = false;

  async function onSubmit() {
    if (busy) return;
    error.clear();
    const ok = [
      check(email, validate.email(email.input.value) ? { key: 'auth.err.signInEmail' } : null),
      check(password, validate.signInPassword(password.input.value)),
    ];
    if (ok.includes(false)) { focusFirstError([email, password]); return; }
    // What was checked is what goes, even if a field changes while the bot check finishes.
    const [address, pw] = [email.input.value, password.input.value];
    busy = true;
    submit.busy();
    try {
      const c = await bot.takeWhenReady();
      if (c.wait) { error.show(t('auth.check.wait')); return; }
      await auth.signIn(address, pw, { captchaToken: c.token });
      try { await loadMe(); } catch (err) { console.warn('could not load the signed-in profile', err); }
      navigate(next, { replace: true });
    } catch (err) {
      const m = errorMessage(err, 'auth');
      error.show(t(m.key, m.params));
      password.input.focus();
    } finally {
      busy = false;
      submit.done();
    }
  }

  const content = form(onSubmit,
    email.root,
    password.root,
    el('p', { class: 'auth-aside-link' }, el('a', { attrs: { href: '#/forgot' } }, t('auth.forgotLink'))),
    bot.root,
    error.node,
    submit.node,
    signupOpen()
      ? el('p', { class: 'auth-switch' }, `${t('auth.noAccount')} `, el('a', { attrs: { href: signUpHref(next) } }, t('auth.createOne')))
      : null);
  return authPage({ title: t('auth.signIn.title'), side: brandSide(), content }).page;
}
