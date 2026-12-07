// A labelled form field with an optional hint, a character counter and an error
// that is linked to the input with aria-describedby.
import { el } from '../core/dom.js';

export function field({ id, label, type = 'text', hint, placeholder, maxLength, counter = false, required = false,
                        autocomplete, value }) {
  const multi = type === 'textarea';
  const attrs = { id, name: id };
  if (!multi) attrs.type = type;
  if (placeholder) attrs.placeholder = placeholder;
  if (maxLength) attrs.maxlength = String(maxLength);
  if (required) attrs.required = true;
  if (autocomplete) attrs.autocomplete = autocomplete;
  const input = el(multi ? 'textarea' : 'input', { class: 'input', attrs });
  if (value !== undefined && value !== null) input.value = String(value);

  const hintEl = hint ? el('p', { class: 'field-hint', attrs: { id: `${id}-hint` } }, hint) : null;
  const errorEl = el('p', { class: 'field-error', attrs: { id: `${id}-error` }, hidden: true });
  const counterEl = counter && maxLength
    ? el('p', { class: 'field-counter', attrs: { id: `${id}-count`, 'aria-live': 'off' } }) : null;

  const describe = () => {
    const ids = [hintEl && hintEl.id, !errorEl.hidden && errorEl.id, counterEl && counterEl.id].filter(Boolean);
    if (ids.length) input.setAttribute('aria-describedby', ids.join(' '));
    else input.removeAttribute('aria-describedby');
  };
  const updateCount = () => {
    if (counterEl) counterEl.textContent = `${input.value.length} / ${maxLength}`;
  };
  if (counterEl) input.addEventListener('input', updateCount);
  updateCount();
  describe();

  const root = el('div', { class: 'field' },
    el('label', { class: 'field-label', attrs: { for: id } }, label),
    hintEl, input, counterEl, errorEl);

  function setError(text) {
    if (text) {
      errorEl.textContent = text;
      errorEl.hidden = false;
      input.setAttribute('aria-invalid', 'true');
    } else {
      errorEl.textContent = '';
      errorEl.hidden = true;
      input.removeAttribute('aria-invalid');
    }
    describe();
  }

  return { root, input, setError, get hasError() { return !errorEl.hidden; } };
}

/** Moves focus to the first field that shows an error. Returns true when there was one. */
export function focusFirstError(fields) {
  const f = fields.find((x) => x && x.hasError);
  if (f) f.input.focus();
  return !!f;
}
