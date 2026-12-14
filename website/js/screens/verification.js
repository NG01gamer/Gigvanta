// Verification (#/verification, employers): the status of the own request, and
// asking to be verified as a company (name, IČO, optional email and website) or
// as a private person (the account's name, a photo of an ID and a selfie).
//
// ID files: the notice comes first and the file inputs stay disabled until
// "I understand" is ticked. A file is checked by its size and first bytes before
// it is sent (api/verification.js). Each slot shows "Uploaded" with "Replace"
// until the request is sent; then the files belong to the moderator's check and
// can't be changed here. After a verified person changes their name, the request
// waits again and the slots open for new files; once the ID photo and the selfie
// are both there, a moderator has them and the status says it is waiting.
// "Replace" also waits for "I understand". ID files are only for a person's
// check: sending a company request deletes any that were uploaded, first.
// While VERIFICATION_OPEN is false (config.js), the screen shows the status and
// a note that verification opens soon instead of the form and the files.
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href } from '../core/router.js';
import { errorMessage } from '../core/refusals.js';
import * as v from '../core/validate.js';
import { getMe, loadMe } from '../core/store.js';
import { verificationOpen } from '../config.js';
import { myVerification, requestVerification, uploadDocument, myDocuments, removeOwnDocuments, folderOpen, statusOf, SLOTS }
  from '../api/verification.js';
import { field, focusFirstError } from '../ui/field.js';
import { formError } from '../ui/authForm.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';

let seq = 0;
const isAbort = (err) => err && err.name === 'AbortError';
const ACCEPT = 'image/jpeg,image/png,application/pdf,.jpg,.jpeg,.png,.pdf';

/** The status line: the state in words, as a badge once verified. */
function statusLine(s) {
  return el('p', { class: `verify-status verify-${s.state}` },
    el('span', { class: s.state === 'verified' ? 'badge badge-verified' : 'verify-status-text' }, t(s.key, s.params)));
}

async function loadState(signal) {
  const row = await myVerification({ signal });
  let docs = [];
  // While verification is closed, only a re-check after a rename needs them (to say whether it waits).
  if (folderOpen(row) && (verificationOpen() || statusOf(row).state === 'renamed')) {
    try { docs = await myDocuments({ signal }); } catch (err) {
      if (isAbort(err)) throw err;
      console.warn('could not list the own ID files', err);
    }
  }
  return { row, docs };
}

export async function render({ signal }) {
  let me = getMe();
  if (!me) {
    try { me = await loadMe(); } catch (err) { if (isAbort(err)) throw err; }
  }
  let state;
  try {
    if (!me) throw new Error('no profile');
    state = await loadState(signal);
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'verify.err.load'), level: 1,
              action: { label: t('form.retry'), href: href('verification'), retry: true } }));
  }

  const n = ++seq;
  const fid = (x) => `vf-${n}-${x}`;
  const h1 = el('h1', { attrs: { tabindex: '-1' } }, t('verify.title'));
  const statusBox = el('div', { attrs: { 'aria-live': 'polite' } });
  const body = el('div', { class: 'verify-body' });
  const root = el('section', { class: 'wrap screen verification' },
    h1, el('p', { class: 'lede' }, t('verify.lede')),
    el('section', { class: 'card verify-status-card', attrs: { 'aria-labelledby': fid('status-h') } },
      el('h2', { attrs: { id: fid('status-h') } }, t('verify.statusTitle')), statusBox),
    body);

  // What the form holds survives a redraw (a refused send keeps it).
  const row0 = state.row || {};
  const form = {
    kind: row0.kind === 'person' ? 'person' : 'company',
    companyName: row0.company_name || '',
    ico: row0.ico || '',
    businessEmail: row0.business_email || '',
    website: row0.website || '',
    understood: false,
  };

  const BODY = { pending: 'verify.pendingBody', renamed: 'verify.renamedBody', renamedReady: 'verify.renamedReadyBody' };
  function drawStatus() {
    const open = verificationOpen();
    const s = statusOf(state.row, state.docs, { open });
    // The re-check notes speak of uploads, which wait until verification opens.
    const more = s.state === 'pending' || open ? BODY[s.state] : null;
    mount(statusBox, [statusLine(s), more ? el('p', { class: 'muted' }, t(more)) : null]);
    return s;
  }

  // A message under the request form, cleared once a file goes up.
  let clearFormError = () => {};

  function draw() {
    const { row } = state;
    const s = drawStatus();
    clearFormError = () => {};
    if (s.state === 'pending') mount(body, sentCard(row));
    // Until requests open, no form and no file upload: only a note (none while new files wait for a moderator).
    else if (!verificationOpen()) {
      mount(body, s.state === 'renamedReady' ? [] : el('p', { class: 'note verify-closed' }, t('verify.closed')));
    }
    else if (s.state === 'renamed' || s.state === 'renamedReady') {
      mount(body, el('section', { class: 'card verify-files' }, ...idFiles({ renamed: true })));
    } else mount(body, requestForm(s.state === 'verified'));
  }

  // ---- a waiting request: what was sent --------------------------------------
  function sentCard(row) {
    const item = (label, value) => (value ? [el('dt', {}, label), el('dd', { class: 'wrap-anywhere' }, value)] : []);
    const list = row.kind === 'company'
      ? [...item(t('verify.field.companyName'), row.company_name), ...item(t('verify.field.ico'), row.ico),
         ...item(t('verify.field.businessEmail'), row.business_email), ...item(t('verify.field.website'), row.website)]
      : [...item(t('verify.field.legalName'), row.legal_name)];
    return el('section', { class: 'card verify-sent', attrs: { 'aria-labelledby': fid('sent-h') } },
      el('h2', { attrs: { id: fid('sent-h') } }, t('verify.sentTitle')),
      el('p', {}, t(row.kind === 'company' ? 'verify.kind.company' : 'verify.kind.person')),
      el('dl', { class: 'verify-details' }, ...list));
  }

  // ---- the ID files ------------------------------------------------------------
  const slotControls = [];
  // After a rename there is no Send step: the notice says when moderators can open the files.
  function idFiles({ renamed = false } = {}) {
    slotControls.length = 0;
    const box = el('input', { attrs: { type: 'checkbox', id: fid('understand'), 'aria-describedby': fid('notice') } });
    box.checked = form.understood;
    box.addEventListener('change', () => {
      form.understood = box.checked;
      for (const control of slotControls) control.disabled = !box.checked;
    });
    return [
      el('h2', { attrs: { id: fid('files-h') } }, t('verify.filesTitle')),
      el('div', { class: 'note verify-notice', attrs: { id: fid('notice') } },
        el('h3', {}, t('verify.noticeTitle')),
        el('p', {}, t(renamed ? 'verify.noticeRenamed' : 'verify.notice'))),
      el('label', { class: 'switch', attrs: { for: fid('understand') } }, box,
        el('span', {}, t('verify.understand'))),
      el('div', { class: 'id-slots' }, ...SLOTS.map(slotNode)),
    ];
  }

  function slotNode(slot) {
    const id = fid(`slot-${slot}`);
    const label = t(`verify.slot.${slot}`);
    const input = el('input', { class: 'input', attrs: { type: 'file', id, accept: ACCEPT, 'aria-describedby': `${id}-hint` } });
    input.disabled = !form.understood;
    const stateEl = el('p', { class: 'id-slot-state', attrs: { 'aria-live': 'polite' } });
    const errorEl = el('p', { class: 'field-error', attrs: { id: `${id}-error` }, hidden: true });
    const replace = el('button', { class: 'btn btn-sm', attrs: { type: 'button', 'aria-label': t('verify.replaceLabel', { slot: label }) } },
      t('verify.replace'));
    replace.disabled = !form.understood;
    slotControls.push(input, replace);

    function showError(text) {
      errorEl.textContent = text || '';
      errorEl.hidden = !text;
      if (text) {
        input.setAttribute('aria-invalid', 'true');
        input.setAttribute('aria-describedby', `${id}-hint ${id}-error`);
      } else {
        input.removeAttribute('aria-invalid');
        input.setAttribute('aria-describedby', `${id}-hint`);
      }
    }
    function drawSlot({ choosing = false } = {}) {
      const has = state.docs.includes(slot);
      input.hidden = has && !choosing;
      replace.hidden = !has || choosing;
      mount(stateEl, has && !choosing ? el('span', { class: 'success' }, t('verify.uploaded')) : null);
    }
    replace.addEventListener('click', () => {
      drawSlot({ choosing: true });
      input.focus();
    });
    input.addEventListener('change', async () => {
      const file = input.files && input.files[0];
      if (!file) return;
      showError(null);
      input.disabled = true;
      mount(stateEl, el('span', { class: 'muted' }, t('verify.uploading')));
      try {
        await uploadDocument(slot, file);
        // uploadDocument deleted the slot's earlier file (found by slotOf) before this one went up under a new name.
        if (!state.docs.includes(slot)) state.docs = [...state.docs, slot];
        input.value = '';
        input.disabled = !form.understood;
        drawSlot();
        replace.focus();
        clearFormError();
        drawStatus();
      } catch (err) {
        input.value = '';
        input.disabled = !form.understood;
        if (!root.isConnected) return;
        const m = errorMessage(err, 'verification');
        // The slot may be empty now (a replaced file is deleted before the upload).
        if (err && err.code !== 'bad_file' && err.status !== 0) {
          try { state.docs = await myDocuments(); } catch { /* keep what we know */ }
          drawStatus();
        }
        drawSlot({ choosing: true });
        mount(stateEl, null);
        showError(t(m.key === 'error.verification' ? 'verify.err.upload' : m.key, m.params));
        input.focus();
      }
    });
    drawSlot();
    return el('div', { class: 'id-slot' },
      el('label', { class: 'field-label', attrs: { for: id } }, label),
      el('p', { class: 'field-hint', attrs: { id: `${id}-hint` } }, t('verify.slotHint')),
      input,
      el('div', { class: 'id-slot-row' }, stateEl, replace),
      errorEl);
  }

  // ---- the request form ----------------------------------------------------------
  function requestForm(verified) {
    const error = formError();
    clearFormError = () => error.clear();
    const f = {
      companyName: field({ id: fid('company'), label: t('verify.field.companyName'), autocomplete: 'organization',
                           maxLength: 200, value: form.companyName }),
      ico: field({ id: fid('ico'), label: t('verify.field.ico'), inputmode: 'numeric', autocomplete: 'off', maxLength: 12,
                   value: form.ico }),
      businessEmail: field({ id: fid('email'), label: t('verify.field.businessEmail'), type: 'email', autocomplete: 'email',
                             maxLength: 254, value: form.businessEmail, hint: t('verify.field.businessEmailHint') }),
      website: field({ id: fid('web'), label: t('verify.field.website'), type: 'url', autocomplete: 'url',
                       placeholder: 'https://', maxLength: 200, value: form.website }),
    };
    const order = ['companyName', 'ico', 'businessEmail', 'website'];
    const remember = () => { for (const k of order) form[k] = f[k].input.value; };
    for (const k of order) f[k].input.addEventListener('input', remember);
    // A free mailbox can't confirm the link to the company: say so under the field.
    const freeMail = el('p', { class: 'note', attrs: { id: fid('email-free'), 'aria-live': 'polite' }, hidden: true },
      t('verify.field.businessEmailFree'));
    f.businessEmail.root.append(freeMail);
    const showFreeMail = () => { freeMail.hidden = !v.freeMailDomain(f.businessEmail.input.value); };
    f.businessEmail.input.addEventListener('input', showFreeMail);
    showFreeMail();
    // The IČO's check digit, as soon as 8 digits are typed (before the first send, too).
    f.ico.input.addEventListener('input', () => {
      if (String(f.ico.input.value).replace(/\s+/g, '').length < 8) { if (!tried) f.ico.setError(null); return; }
      const e = v.ico(f.ico.input.value);
      f.ico.setError(e ? t(e.key, e.params) : null);
    });

    // The name is changed under Me, Edit profile.
    const legal = field({ id: fid('legal'), label: t('verify.field.legalName'), value: me.fullName || '',
                          hint: [t('verify.legalNameHint'), ' ', el('a', { attrs: { href: href('me') } }, t('verify.legalNameLink'))] });
    legal.input.readOnly = true;

    // ID files are only for a person's check; a company request goes without them.
    const dropsFiles = el('p', { class: 'note' }, t('verify.companyDropsFiles'));
    const company = el('div', { class: 'stack verify-company' }, dropsFiles, f.companyName.root, f.ico.root,
      f.businessEmail.root, f.website.root);
    const person = el('div', { class: 'stack verify-person' }, legal.root,
      el('section', { class: 'verify-files', attrs: { 'aria-labelledby': fid('files-h') } }, ...idFiles()));

    const kindRadio = (value) => {
      const rid = fid(`kind-${value}`);
      const input = el('input', { attrs: { type: 'radio', name: fid('kind'), id: rid, value, 'aria-describedby': `${rid}-body` } });
      input.checked = form.kind === value;
      input.addEventListener('change', () => {
        if (!input.checked) return;
        form.kind = value;
        showKind();
      });
      return el('div', { class: 'verify-kind' },
        el('label', { class: 'choice', attrs: { for: rid } }, input, el('span', {}, t(`verify.kind.${value}`))),
        el('p', { class: 'muted small', attrs: { id: `${rid}-body` } }, t(`verify.kind.${value}Body`)));
    };
    const kinds = el('fieldset', { class: 'choice-group' },
      el('legend', { class: 'field-label' }, t('verify.kind.legend')),
      el('div', { class: 'choice-row' }, kindRadio('company'), kindRadio('person')));
    function showKind() {
      company.hidden = form.kind !== 'company';
      dropsFiles.hidden = !state.docs.length;
      person.hidden = form.kind !== 'person';
      error.clear();
    }
    showKind();

    const send = el('button', { class: 'btn btn-primary', attrs: { type: 'submit' } }, t('verify.send'));
    let tried = false;
    function check() {
      const errs = {
        companyName: v.companyName(f.companyName.input.value),
        ico: v.ico(f.ico.input.value),
        businessEmail: v.businessEmail(f.businessEmail.input.value),
        website: v.website(f.website.input.value),
      };
      for (const k of order) f[k].setError(errs[k] ? t(errs[k].key, errs[k].params) : null);
      return !order.some((k) => errs[k]);
    }

    async function submit() {
      error.clear();
      let args;
      if (form.kind === 'company') {
        tried = true;
        if (!check()) { focusFirstError(order.map((k) => f[k])); return; }
        args = { kind: 'company', companyName: f.companyName.input.value, ico: f.ico.input.value,
                 businessEmail: f.businessEmail.input.value, website: f.website.input.value.trim() };
      } else {
        if (!state.docs.includes('document') || !state.docs.includes('selfie')) {
          error.show(t('refusal.documents_missing'));
          return;
        }
        args = { kind: 'person', legalName: me.fullName || '' };
      }
      send.disabled = true;
      send.setAttribute('aria-busy', 'true');
      send.textContent = t('form.wait');
      try {
        // Files uploaded for a person's check are deleted first: once a company
        // request waits, the folder is closed and they couldn't be removed here.
        if (args.kind === 'company' && state.docs.length) {
          await removeOwnDocuments();
          state.docs = [];
        }
        await requestVerification(args);
        state = await loadState();
        if (!root.isConnected) return;
        draw();
        toast(t('verify.sent'), 'success');
        h1.focus();
      } catch (err) {
        if (!root.isConnected) return;
        send.disabled = false;
        send.removeAttribute('aria-busy');
        send.textContent = t('verify.send');
        const m = errorMessage(err, 'verification');
        error.show(t(m.key, m.params));
      }
    }

    const formEl = el('form', { class: 'card verify-form stack', attrs: { novalidate: true, 'aria-labelledby': fid('form-h') } },
      el('h2', { attrs: { id: fid('form-h') } }, t(verified ? 'verify.changeTitle' : 'verify.formTitle')),
      kinds, company, person, error.node,
      el('div', { class: 'form-actions' }, send),
      verified ? el('p', { class: 'muted small' }, t('verify.changeNote')) : null);
    formEl.addEventListener('submit', (e) => { e.preventDefault(); submit(); });
    formEl.addEventListener('input', () => { if (tried && form.kind === 'company') check(); });
    return formEl;
  }

  draw();
  return root;
}
