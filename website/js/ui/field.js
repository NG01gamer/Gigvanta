// A labelled form field (text, textarea or select) with an optional hint, a
// character counter and an error that is linked to the input with aria-describedby.
import { el } from '../core/dom.js';

/** <option>s from [[value, text], …]; an item {group, options} becomes an <optgroup> labelled `group`. */
export function optionNodes(options) {
  return options.map((o) => (Array.isArray(o)
    ? el('option', { attrs: { value: String(o[0]) } }, o[1])
    : el('optgroup', { attrs: { label: o.group } }, ...optionNodes(o.options))));
}

/**
 * field({id, label, type?, …}). type 'select' takes options: [[value, text], …], or
 * {group, options} items for <optgroup>s; its placeholder becomes a first, empty option.
 */
export function field({ id, label, type = 'text', hint, placeholder, maxLength, counter = false, required = false,
                        autocomplete, value, options = [], inputmode }) {
  const multi = type === 'textarea';
  const select = type === 'select';
  const attrs = { id, name: id };
  if (!multi && !select) attrs.type = type;
  if (placeholder && !select) attrs.placeholder = placeholder;
  if (maxLength) attrs.maxlength = String(maxLength);
  if (required) attrs.required = true;
  if (autocomplete) attrs.autocomplete = autocomplete;
  if (inputmode) attrs.inputmode = inputmode;
  const input = select
    ? el('select', { class: 'input', attrs },
      placeholder ? el('option', { attrs: { value: '' } }, placeholder) : null,
      ...optionNodes(options))
    : el(multi ? 'textarea' : 'input', { class: 'input', attrs });
  if (value !== undefined && value !== null) input.value = String(value);
  // A value that isn't among the options leaves the empty one chosen.
  if (select && input.selectedIndex < 0) input.selectedIndex = 0;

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
