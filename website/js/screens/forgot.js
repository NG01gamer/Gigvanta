// Forgot password (#/forgot), in two steps: ask for a code by email, then enter
// the code with a new password. The code signs in; then the password is set.
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { navigate } from '../core/router.js';
import * as validate from '../core/validate.js';
import { errorMessage } from '../core/refusals.js';
import { loadMe } from '../core/store.js';
import * as auth from '../api/auth.js';
import { field, focusFirstError } from '../ui/field.js';
import { botCheck } from '../ui/botCheck.js';
import { toast } from '../ui/toast.js';
import { authPage, brandSide, formError, submitButton, check, form } from '../ui/authForm.js';

const text = (err, ctx) => { const m = errorMessage(err, ctx); return t(m.key, m.params); };

/** The reset code as typed or pasted, without spaces: "1234 5678" -> "12345678". */
export const cleanCode = (v) => String(v ?? '').replace(/\s+/g, '');

/** null for a code of 6 to 10 digits, else what is wrong with it ({key}). */
export function codeProblem(v) {
  const c = cleanCode(v);
  if (!c) return { key: 'auth.err.code' };
  return /^\d{6,10}$/.test(c) ? null : { key: 'auth.err.codeDigits' };
}

export async function render() {
  const slot = el('div', { class: 'auth-steps' });
  let address = '';

  function stepOne() {
    const email = field({ id: 'fp-email', label: t('auth.email'), type: 'email', autocomplete: 'email', required: true,
                          value: address });
    const bot = botCheck();
    const error = formError();
    const submit = submitButton(t('auth.forgot.send'));
    let busy = false;
    async function onSubmit() {
      if (busy) return;
      error.clear();
      if (!check(email, validate.email(email.input.value))) { focusFirstError([email]); return; }
      busy = true;
      submit.busy();
      try {
        address = email.input.value.trim();
        const c = await bot.takeWhenReady();
        if (c.wait) { error.show(t('auth.check.wait')); return; }
        await auth.sendRecoveryCode(address, { captchaToken: c.token });
        stepTwo();
      } catch (err) {
        error.show(text(err, 'auth'));
      } finally {
        busy = false;
        submit.done();
      }
    }
    mount(slot, form(onSubmit,
      el('p', { class: 'muted' }, t('auth.forgot.body')),
      email.root, bot.root, error.node, submit.node,
      el('p', { class: 'auth-switch' }, el('a', { attrs: { href: '#/sign-in' } }, t('auth.forgot.backToSignIn')))));
  }

  function stepTwo() {
    // The code has 8 digits (supabase/config.toml otp_length); the hosted project
    // may still send 6 until its dashboard value changes, so 6 to 10 are taken.
    const code = field({ id: 'fp-code', label: t('auth.forgot.code'), hint: t('auth.forgot.codeHint'),
                         autocomplete: 'one-time-code', required: true, maxLength: 14 });
    code.input.setAttribute('inputmode', 'numeric');
    const pw = field({ id: 'fp-password', label: t('auth.forgot.newPassword'), type: 'password',
                       placeholder: t('auth.newPasswordPlaceholder'), autocomplete: 'new-password', required: true });
    const pw2 = field({ id: 'fp-password2', label: t('auth.forgot.newPassword2'), type: 'password',
                        autocomplete: 'new-password', required: true });
    const error = formError();
    const submit = submitButton(t('auth.forgot.submit'));
    let busy = false;
    async function onSubmit() {
      if (busy) return;
      error.clear();
      const ok = [
        check(code, codeProblem(code.input.value)),
        check(pw, validate.newPassword(pw.input.value)),
        check(pw2, pw2.input.value === pw.input.value ? null : { key: 'auth.err.mismatch' }),
      ];
      if (ok.includes(false)) { focusFirstError([code, pw, pw2]); return; }
      busy = true;
      submit.busy();
      try {
        try {
          await auth.verifyRecoveryCode(address, cleanCode(code.input.value));
        } catch (err) {
          const st = err && err.status;
          error.show(st === 0 || st === 429 ? text(err, 'auth') : t('auth.err.badCode'));
          code.input.focus();
          return;
        }
        await auth.setPassword(pw.input.value);
        try { await loadMe(); } catch (err) { console.warn('could not load the signed-in profile', err); }
        toast(t('auth.forgot.done'), 'success');
        navigate('#/jobs', { replace: true });
      } catch (err) {
        error.show(text(err, 'account'));
      } finally {
        busy = false;
        submit.done();
      }
    }
    const resend = el('button', { class: 'btn-link', attrs: { type: 'button' } }, t('auth.forgot.resend'));
    resend.addEventListener('click', () => { stepOne(); slot.querySelector('input').focus(); });
    mount(slot, el('div', { class: 'stack' },
      el('p', { class: 'success', attrs: { role: 'status' } }, t('auth.forgot.sent', { email: address })),
      el('h2', {}, t('auth.forgot.step2')),
      form(onSubmit, code.root, pw.root, pw2.root, error.node, submit.node, el('p', { class: 'auth-switch' }, resend))));
    code.input.focus();
  }

  stepOne();
  return authPage({ title: t('auth.forgot.title'), side: brandSide(), content: slot }).page;
}
