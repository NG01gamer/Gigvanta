// Post a job and Edit job (#/post-job, #/post-job/<id>, employers, ui-reference §5.12):
// the job, pay and time, who can apply, and beside them "From post to paid".
// The same checks as the app, before anything is sent; the server decides the rest.
//
// Editing warns before saving: once someone is accepted the pay can only go up,
// and a higher minimum age closes the applications of anyone now too young.
// Applicants' ages are private, so the note says how many could be affected and
// the save then says how many the server closed.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href, navigate, routeAvailable } from '../core/router.js';
import {
  CATEGORIES, DURATION_KINDS, EXPERIENCE_LEVELS, LOCATION_GROUPS, ONLINE, categoryLabel, locationGroupLabel,
  locationLabel,
} from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import * as v from '../core/validate.js';
import { createJob, updateJob, myJob, applicantSummary, closedSince, jobPatch, AGES, minAgeChoices }
  from '../api/jobs.js';
import { field, focusFirstError } from '../ui/field.js';
import { formError } from '../ui/authForm.js';
import { skillList } from '../ui/jobCard.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';

let seq = 0;

const isAbort = (err) => err && err.name === 'AbortError';

/** Where a saved job takes the person: My jobs, or the job itself in a build without it. */
const afterSave = (id) => (routeAvailable('myJobs') ? '#/my-jobs' : href('job', { id }));

function cantEdit() {
  return el('section', { class: 'wrap screen' },
    empty({ title: t('post_job.cantEdit'), body: t('post_job.cantEditBody'), level: 1,
            action: routeAvailable('myJobs') ? { label: t('post_job.backToMyJobs'), href: '#/my-jobs' } : null }));
}

function guide() {
  return el('aside', { class: 'post-guide', attrs: { 'aria-labelledby': 'post-guide-title' } },
    el('h2', { attrs: { id: 'post-guide-title' } }, t('post_job.guide.title')),
    el('ol', { class: 'post-guide-steps' },
      ...[1, 2, 3, 4].map((i) => el('li', {},
        el('h3', {}, t(`post_job.guide.${i}.title`)),
        el('p', { class: 'muted' }, t(`post_job.guide.${i}.body`))))));
}

function group(id, title, ...children) {
  return el('fieldset', { class: 'form-group' },
    el('legend', {}, el('h2', { attrs: { id } }, title)), ...children);
}

export async function render({ params, signal }) {
  const id = params && params.id;
  let job = null;
  let summary = { accepted: 0, waiting: [] };
  if (id) {
    try {
      [job, summary] = await Promise.all([
        myJob(id, { signal }),
        applicantSummary(id, { signal }).catch((err) => {
          if (isAbort(err)) throw err;
          console.warn('could not load the applications', err);
          return summary;
        }),
      ]);
    } catch (err) {
      if (signal && signal.aborted) throw err;
      const m = errorMessage(err, 'generic');
      return el('section', { class: 'wrap screen' },
        empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'error.screen'), level: 1,
                action: { label: t('form.retry'), href: href('postJob', { id }), retry: true } }));
    }
    if (!job) return cantEdit();
  }

  const n = ++seq;
  const fid = (x) => `pj-${n}-${x}`;
  const j = job || {};
  const choose = t('post_job.choose');
  let payType = j.payment_type === 'fixed' ? 'fixed' : 'hourly';
  const payLocked = !!job && summary.accepted > 0;

  const f = {
    title: field({ id: fid('title'), label: t('post_job.field.title'), placeholder: t('post_job.ph.title'),
                   value: j.title }),
    description: field({ id: fid('desc'), label: t('post_job.field.description'), type: 'textarea',
                         placeholder: t('post_job.ph.description'), value: j.description }),
    category: field({ id: fid('cat'), label: t('post_job.field.category'), type: 'select', placeholder: choose,
                      options: CATEGORIES.map((c) => [c, categoryLabel(c)]), value: j.category }),
    location: field({ id: fid('loc'), label: t('post_job.field.location'), type: 'select', placeholder: choose,
                      options: LOCATION_GROUPS.map((g) => ({ group: locationGroupLabel(g.key),
                                                             options: g.places.map((p) => [p, locationLabel(p)]) })),
                      value: j.location }),
    skills: field({ id: fid('skills'), label: t('post_job.field.skills'), placeholder: t('post_job.ph.skills'),
                    value: j.skills }),
    payment: field({ id: fid('pay'), label: t(`post_job.field.${payType === 'fixed' ? 'payFixed' : 'payHourly'}`),
                     placeholder: t('post_job.ph.pay'), inputmode: 'numeric', autocomplete: 'off',
                     value: j.payment !== undefined && j.payment !== null ? Math.round(Number(j.payment)) : '' }),
    duration_kind: field({ id: fid('dk'), label: t('post_job.field.durationKind'), type: 'select', placeholder: choose,
                           options: DURATION_KINDS.map((k) => [k, t(`duration.${k}`)]), value: j.duration_kind }),
    duration: field({ id: fid('sched'), label: t('post_job.field.schedule'), placeholder: t('post_job.ph.schedule'),
                      value: j.duration }),
    experience_level: field({ id: fid('exp'), label: t('post_job.field.experience'), type: 'select',
                              options: EXPERIENCE_LEVELS.map((k) => [k, t(`experience.${k}`)]),
                              value: j.experience_level || 'none' }),
    min_age: field({ id: fid('age'), label: t('post_job.field.minAge'), type: 'select',
                     options: minAgeChoices(j.min_age).map((a) => [a, AGES.includes(a)
                       ? t(`post_job.age.${a}`) : t('post_job.age.other', { age: a })]),
                     value: minAgeChoices(j.min_age).includes(Number(j.min_age)) ? Number(j.min_age) : 15 }),
  };
  const order = ['title', 'description', 'category', 'location', 'skills', 'payment', 'duration_kind', 'duration',
                 'experience_level', 'min_age'];

  // Payment type: Hourly | Fixed. Locked pay keeps its type.
  const payLabel = f.payment.root.querySelector('label');
  const typeRadio = (value) => {
    const rid = fid(`type-${value}`);
    const input = el('input', { attrs: { type: 'radio', name: fid('type'), id: rid, value } });
    input.checked = payType === value;
    if (payLocked && value !== j.payment_type) input.disabled = true;
    input.addEventListener('change', () => {
      if (!input.checked) return;
      payType = value;
      payLabel.textContent = t(`post_job.field.${value === 'fixed' ? 'payFixed' : 'payHourly'}`);
    });
    return el('label', { class: 'choice', attrs: { for: rid } }, input, el('span', {}, t(`post_job.type.${value}`)));
  };
  const payTypes = el('fieldset', { class: 'choice-group pay-types' },
    el('legend', { class: 'field-label' }, t('post_job.field.paymentType')),
    el('div', { class: 'choice-row' }, typeRadio('hourly'), typeRadio('fixed')));

  const remoteBox = el('input', { attrs: { type: 'checkbox', id: fid('remote') } });
  remoteBox.checked = !!j.remote;
  const remoteSwitch = el('label', { class: 'switch', attrs: { for: fid('remote') } }, remoteBox,
    el('span', {}, t('post_job.field.remote')));
  // An Online job is always remote (the server ticks it too): the switch is
  // ticked and locked while Online is chosen, and gets the person's choice back after.
  const onlineNote = el('p', { class: 'field-hint', attrs: { id: fid('remote-hint'), 'aria-live': 'polite' }, hidden: true },
    t('post_job.onlineRemote'));
  const remote = el('div', { class: 'field remote-field' }, remoteSwitch, onlineNote);
  let ownRemote = remoteBox.checked;
  remoteBox.addEventListener('change', () => { if (!remoteBox.disabled) ownRemote = remoteBox.checked; });
  function lockRemote() {
    const online = f.location.input.value === ONLINE;
    remoteBox.disabled = online;
    remoteBox.checked = online || ownRemote;
    onlineNote.hidden = !online;
    if (online) remoteBox.setAttribute('aria-describedby', onlineNote.id); else remoteBox.removeAttribute('aria-describedby');
  }
  f.location.input.addEventListener('change', lockRemote);
  lockRemote();

  const payNote = payLocked ? el('p', { class: 'muted small pay-note' }, t('post_job.payLocked')) : null;
  // The red note under Minimum age: shown while the chosen age is above the job's
  // and someone is waiting or accepted.
  const ageNote = el('p', { class: 'field-error age-note', attrs: { id: fid('age-note'), 'aria-live': 'polite' }, hidden: true });
  function drawAgeNote() {
    const age = Number(f.min_age.input.value);
    const show = !!job && age > Number(j.min_age || 15) && summary.waiting.length > 0;
    ageNote.hidden = !show;
    ageNote.textContent = show ? t('post_job.ageNote', { count: summary.waiting.length, age }) : '';
  }
  f.min_age.input.addEventListener('change', drawAgeNote);
  drawAgeNote();

  const error = formError();
  let tried = false;

  function values() {
    return {
      title: f.title.input.value.trim(),
      description: f.description.input.value.trim(),
      category: f.category.input.value,
      location: f.location.input.value,
      payment_type: payType,
      payment: f.payment.input.value,
      duration_kind: f.duration_kind.input.value,
      duration: f.duration.input.value.trim(),
      experience_level: f.experience_level.input.value,
      remote: remoteBox.checked,
      skills: skillList(f.skills.input.value).join(', '),
      min_age: Number(f.min_age.input.value),
    };
  }

  /** Marks every field that needs fixing; true when there is nothing to fix. */
  function check() {
    const errs = v.jobFields(values());
    for (const k of order) f[k].setError(errs[k] ? t(errs[k].key, errs[k].params) : null);
    return !order.some((k) => errs[k]);
  }

  const buttons = [];
  // The main button is the form's submit button, so Enter in a one-line field
  // presses it (the browser's own implicit submission): the same click, the same
  // checks, and nothing while a save is under way. Enter in the description is a
  // new line.
  const button = (label, primary, onClick) => {
    const b = el('button', { class: `btn ${primary ? 'btn-primary' : ''}`.trim(),
                             attrs: { type: primary ? 'submit' : 'button' } }, label);
    b.addEventListener('click', () => onClick(b, label));
    buttons.push(b);
    return b;
  };
  function busy(b, on, label) {
    for (const x of buttons) x.disabled = on;
    if (on) { b.setAttribute('aria-busy', 'true'); b.textContent = t('form.wait'); } else { b.removeAttribute('aria-busy'); b.textContent = label; }
  }

  async function submit(b, label, { publish = false } = {}) {
    tried = true;
    error.clear();
    if (!check()) {
      focusFirstError(order.map((k) => f[k]));
      return;
    }
    const fields = { ...values(), payment: v.wholeCrowns(f.payment.input.value) };
    busy(b, true, label);
    try {
      if (!job) {
        const saved = await createJob(fields, { publish });
        if (signal && signal.aborted) return;
        toast(t(publish ? 'post_job.published' : 'post_job.draftSaved'), 'success');
        navigate(afterSave(saved && saved.id));
        return;
      }
      const patch = jobPatch(j, fields);
      if (publish) patch.status = 'open';
      const raised = 'min_age' in patch && patch.min_age > Number(j.min_age || 15);
      if (Object.keys(patch).length) await updateJob(j.id, patch);
      let closed = 0;
      if (raised) {
        closed = await closedSince(summary.waiting).catch((err) => { console.warn('could not count the closed applications', err); return 0; });
      }
      if (signal && signal.aborted) return;
      toast(publish ? t('post_job.published') : closed ? t('post_job.closedByAge', { count: closed }) : t('post_job.saved'),
            'success');
      navigate(afterSave(j.id));
    } catch (err) {
      busy(b, false, label);
      if (signal && signal.aborted) return;
      const m = errorMessage(err, 'job');
      const key = m.key === 'error.job' && job ? 'post_job.err.save' : m.key;
      error.show(t(key, m.params));
    }
  }

  const draft = !job || j.status === 'draft';
  const actions = el('div', { class: 'form-actions' },
    !job ? button(t('post_job.publish'), true, (b, l) => submit(b, l, { publish: true })) : null,
    !job ? button(t('post_job.saveAsDraft'), false, (b, l) => submit(b, l)) : null,
    job && draft ? button(t('post_job.publish'), true, (b, l) => submit(b, l, { publish: true })) : null,
    job && !draft ? button(t('post_job.saveChanges'), true, (b, l) => submit(b, l)) : null,
    job && draft ? button(t('post_job.saveDraft'), false, (b, l) => submit(b, l)) : null,
    job ? el('a', { class: 'btn', attrs: { href: afterSave(j.id) } }, t('form.cancel')) : null);

  const form = el('form', { class: 'card post-job-form', attrs: { novalidate: true } },
    group(fid('g1'), t('post_job.group.job'), f.title.root, f.description.root,
      el('div', { class: 'form-pair' }, f.category.root, f.location.root), f.skills.root),
    group(fid('g2'), t('post_job.group.pay'),
      el('div', { class: 'form-pair' }, payTypes, f.payment.root), payNote,
      el('div', { class: 'form-pair' }, f.duration_kind.root, f.duration.root)),
    group(fid('g3'), t('post_job.group.who'),
      el('div', { class: 'form-pair' }, f.experience_level.root, f.min_age.root), ageNote, remote),
    error.node,
    actions);
  form.addEventListener('submit', (e) => e.preventDefault());
  // Once a save was tried, the marks follow what is typed.
  const recheck = () => { if (tried) check(); };
  form.addEventListener('input', recheck);
  form.addEventListener('change', recheck);

  const intro = !job ? 'new' : j.status === 'draft' ? 'draft' : j.status === 'closed' ? 'closed' : 'open';
  const page = el('section', { class: 'wrap screen post-job' },
    el('h1', { attrs: { tabindex: '-1' } }, t(job ? 'post_job.editTitle' : 'post_job.title')),
    el('p', { class: 'lede' }, t(`post_job.intro.${intro}`)),
    el('div', { class: 'post-job-layout' }, form, guide()));
  if (job) page.dataset.screenTitle = t('post_job.editTitle');
  return page;
}
