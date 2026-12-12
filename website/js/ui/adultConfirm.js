// What an employer without a year of birth sees (an account from before sign-up
// asked employers for one): employers on Gigvanta must be 18 or over, so until
// they confirm a year of 18 or over (once, rpc/confirm_birth_year) the server
// publishes none of their jobs and starts no chat with anyone under 18
// (hint adult_unconfirmed). An employer whose year says under 18 gets a note
// instead of the form: the year can't be given again.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { pragueYear } from '../core/format.js';
import * as validate from '../core/validate.js';
import { errorMessage } from '../core/refusals.js';
import { getMe, loadMe } from '../core/store.js';
import { confirmBirthYear } from '../api/profiles.js';
import { field } from './field.js';

let seq = 0;

/** adultState(me) -> 'confirm' (no year yet), 'under18' (the year says under 18) or null. */
export function adultState(me) {
  if (!me || me.role !== 'employer') return null;
  if (!me.birthYear) return 'confirm';
  return typeof me.age === 'number' && me.age < 18 ? 'under18' : null;
}

/**
 * adultConfirm({onDone?}) -> the card, or null when the signed-in account
 * needs none. onDone runs once the year is saved (the card says thank you).
 */
export function adultConfirm({ onDone } = {}) {
  const state = adultState(getMe());
  if (!state) return null;
  const n = ++seq;
  const hid = `adult-${n}-title`;
  if (state === 'under18') {
    return el('section', { class: 'note note-warning adult-confirm', attrs: { 'aria-labelledby': hid } },
      el('h2', { attrs: { id: hid } }, t('adult.title')),
      el('p', {}, t('adult.under18')));
  }
  const year = field({ id: `adult-${n}-year`, label: t('auth.birthYear'),
                       hint: t('auth.birthYearHint', { year: String(pragueYear() - 30) }),
                       autocomplete: 'bday-year', maxLength: 4, required: true, inputmode: 'numeric' });
  const button = el('button', { class: 'btn btn-primary', attrs: { type: 'submit' } }, t('adult.button'));
  const form = el('form', { class: 'adult-confirm-form', attrs: { novalidate: true } }, year.root,
    el('div', { class: 'settings-actions' }, button));
  const body = el('p', {}, t('adult.body'));
  const card = el('section', { class: 'card adult-confirm', attrs: { 'aria-labelledby': hid } },
    el('h2', { attrs: { id: hid } }, t('adult.title')),
    body,
    form);
  let busy = false;
  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    if (busy) return;
    const problem = validate.birthYear(year.input.value, 'employer');
    year.setError(problem ? t(problem.key, problem.params) : null);
    if (problem) { year.input.focus(); return; }
    busy = true;
    button.disabled = true;
    button.textContent = t('adult.busy');
    try {
      await confirmBirthYear(year.input.value.trim());
      try { await loadMe(); } catch (err) { console.warn('could not load the signed-in profile', err); }
      const done = el('p', { class: 'success', attrs: { role: 'status', tabindex: '-1' } }, t('adult.done'));
      form.replaceWith(done);
      body.remove();
      done.focus();
      if (onDone) onDone();
    } catch (err) {
      const m = errorMessage(err, 'account');
      year.setError(t(m.key, m.params));
      year.input.focus();
    } finally {
      busy = false;
      button.disabled = false;
      button.textContent = t('adult.button');
    }
  });
  return card;
}
