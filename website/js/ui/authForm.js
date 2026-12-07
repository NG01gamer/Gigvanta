// Shared pieces of the sign-in, create-account and reset-password screens:
// the two-column page, the form-level error, the busy submit button and the
// field check that turns a validate.* result into text.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';

/** authPage({title, side: {eyebrow?, title, body}, content}) -> the screen. */
export function authPage({ title, side, content }) {
  const sideTitle = el('h2', { class: 'auth-side-title' }, side.title);
  const sideBody = el('p', { class: 'muted' }, side.body);
  const page = el('section', { class: 'wrap screen auth' },
    el('div', { class: 'auth-main' },
      el('h1', { attrs: { tabindex: '-1' } }, title),
      content),
    el('aside', { class: 'auth-side' },
      side.eyebrow ? el('p', { class: 'eyebrow' }, side.eyebrow) : null,
      sideTitle, sideBody));
  return { page, setSide({ title: st, body }) { sideTitle.textContent = st; sideBody.textContent = body; } };
}

/** The brand side of sign-in and reset. */
export function brandSide() {
  return { eyebrow: t('auth.brand.eyebrow'), title: t('auth.brand.title'), body: t('auth.brand.body') };
}

/** A form-level error above the submit button, read out when it appears. */
export function formError() {
  const node = el('p', { class: 'form-error', attrs: { role: 'alert' }, hidden: true });
  return {
    node,
    show(text) { node.textContent = text; node.hidden = false; },
    clear() { node.textContent = ''; node.hidden = true; },
  };
}

/** A submit button that reads `busyLabel` and is disabled while the form works. */
export function submitButton(label, busyLabel) {
  const node = el('button', { class: 'btn btn-primary btn-lg auth-submit', attrs: { type: 'submit' } }, label);
  return {
    node,
    busy() { node.disabled = true; node.setAttribute('aria-busy', 'true'); node.textContent = busyLabel || t('form.wait'); },
    done() { node.disabled = false; node.removeAttribute('aria-busy'); node.textContent = label; },
  };
}

/** Shows a validate.* result ({key, params} | null) on a field. Returns true when it is fine. */
export function check(f, result) {
  f.setError(result ? t(result.key, result.params) : null);
  return !result;
}

/** A <form> that never submits itself; onSubmit gets the event already stopped. */
export function form(onSubmit, ...children) {
  return el('form', {
    class: 'auth-form', attrs: { novalidate: true },
    on: { submit: (e) => { e.preventDefault(); onSubmit(); } },
  }, ...children);
}
