// Fills a LOCAL Gigvanta stack with invented sample data for advertisement
// footage: three sample employers, eight jobs, one sample student who has
// applied and been accepted, a short chat and a few saved jobs, and a second
// sample worker whose applications wait for the employer's answer. Everything goes through the
// public API, like the apps, so the real rules (ages, contact limits) apply.
//
// It refuses any URL that is not 127.0.0.1 or localhost: footage is never
// made from, or written into, the live service.
//
//   node capture/seed.mjs            (reads SUPABASE_URL / SUPABASE_ANON_KEY)
//
// Prints the accounts as JSON on stdout for capture.mjs.

const URL_ = (process.env.SUPABASE_URL || '').replace(/\/+$/, '');
const ANON = process.env.SUPABASE_ANON_KEY || '';
const host = (() => { try { return new URL(URL_).hostname; } catch { return ''; } })();
if (!URL_ || !ANON) throw new Error('set SUPABASE_URL and SUPABASE_ANON_KEY (supabase/dev/stack.sh env)');
if (!['127.0.0.1', 'localhost'].includes(host)) throw new Error(`refusing to seed ${host}: sample data goes only into a local stack`);

const PASSWORD = 'sample-footage-only-1';
const DOMAIN = 'sample.gigvanta.invalid';
const prague = Number(new Intl.DateTimeFormat('en', { timeZone: 'Europe/Prague', year: 'numeric' }).format(new Date()));

async function call(method, path, { token, body, prefer, query } = {}) {
  const u = new URL(URL_ + path);
  for (const [k, v] of Object.entries(query || {})) u.searchParams.set(k, v);
  const headers = { apikey: ANON, 'Content-Type': 'application/json' };
  if (token) headers.Authorization = `Bearer ${token}`;
  if (prefer) headers.Prefer = prefer;
  const r = await fetch(u, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await r.text();
  const data = text ? JSON.parse(text) : null;
  if (!r.ok) throw new Error(`${method} ${path} -> ${r.status} ${text}`);
  return data;
}

async function account(key, role, fullName, age, extra = {}) {
  const email = `${key}@${DOMAIN}`;
  try {
    const s = await call('POST', '/auth/v1/token', { query: { grant_type: 'password' }, body: { email, password: PASSWORD } });
    return { key, email, token: s.access_token, session: s, id: s.user.id, existed: true };
  } catch { /* new */ }
  const s = await call('POST', '/auth/v1/signup', {
    body: { email, password: PASSWORD, data: { full_name: fullName, role, birth_year: prague - age - 1 } } });
  if (!s.access_token) throw new Error('sign-up needs email confirmation; use the local stack');
  const acc = { key, email, token: s.access_token, session: s, id: s.user.id, existed: false };
  if (Object.keys(extra).length) {
    await call('PATCH', '/rest/v1/profiles', { token: acc.token, body: extra, prefer: 'return=minimal', query: { id: `eq.${acc.id}` } });
  }
  return acc;
}

const cafe = await account('cafe', 'employer', 'Kavárna U Parku', 34,
  { bio: 'Malá kavárna u parku. Ukázkový účet pro video.', location: 'Praha 7' });
const garden = await account('garden', 'employer', 'Zahradnictví Zelený kout', 41,
  { bio: 'Zahradnictví a sezónní brigády. Ukázkový účet pro video.', location: 'Praha 8' });
const family = await account('family', 'employer', 'Jana Dvořáková', 38,
  { bio: 'Hledám pomoc s doučováním a venčením psa. Ukázkový účet pro video.', location: 'Praha 6' });
const student = await account('student', 'worker', 'Tereza Nováková', 16,
  { bio: 'Studentka gymnázia, ráda pracuji s lidmi.', location: 'Praha 7', skills: 'komunikace, angličtina, káva' });
const adam = await account('adam', 'worker', 'Adam Svoboda', 19,
  { bio: 'Student fotografie, rád fotím jídlo.', location: 'Praha 3', skills: 'fotografie, Instagram, Canva' });

const JOBS = [
  [cafe, 'Pomoc za barem o víkendu', 'Retail assistance', 'Praha 7', 'hourly', 170, 'So–Ne, 6 h', false, 'komunikace, pečlivost', 15,
    'Příprava nápojů, úklid stolů a doplňování zásob. Zaškolíme vás první den.'],
  [family, 'Doučování angličtiny', 'Tutoring', 'Praha 6', 'hourly', 250, '2× týdně, 1 h', false, 'angličtina', 16,
    'Doučování angličtiny pro žáka 6. třídy, odpoledne po škole.'],
  [family, 'Venčení psa po škole', 'Pet sitting', 'Praha 6', 'hourly', 160, 'Po–Pá, 1 h', false, 'psi, spolehlivost', 15,
    'Procházka s přátelským labradorem ve Stromovce.'],
  [garden, 'Sázení cibulovin', 'Gardening', 'Praha 8', 'hourly', 165, '3 dny', false, 'manuální práce', 15,
    'Sázení tulipánů a narcisů do záhonů v zahradnictví.'],
  [cafe, 'Fotky jídel na Instagram', 'Social media management', 'Praha 7', 'fixed', 1200, '2 dny', false, 'fotografie, Instagram', 16,
    'Nafoťte naše nové menu a připravte 10 příspěvků na sociální sítě.'],
  [garden, 'Pomoc na vánočních trzích', 'Retail assistance', 'Praha 1', 'hourly', 190, 'Víkendy v prosinci', false, 'prodej, angličtina', 16,
    'Prodej vánočních věnců a dekorací na stánku.'],
  [cafe, 'Úprava jídelního lístku v Canvě', 'Graphic design', 'Praha 7', 'fixed', 800, '1 týden', true, 'Canva, grafika', 15,
    'Přepracování jídelního lístku do moderní podoby, dvě varianty.'],
  [garden, 'Hrabání listí', 'Gardening', 'Praha 6', 'fixed', 900, '1 den', false, '', 15,
    'Úklid listí na zahradě rodinného domu, nářadí zapůjčíme.'],
];

const jobs = {};
const existing = await call('GET', '/rest/v1/jobs', { token: cafe.token, query: { select: 'id,title', limit: '100' } });
for (const [emp, title, category, location, payment_type, payment, duration, remote, skills, min_age, description] of JOBS) {
  const have = existing.find((j) => j.title === title);
  if (have) { jobs[title] = have.id; continue; }
  const rows = await call('POST', '/rest/v1/jobs', { token: emp.token, prefer: 'return=representation',
    body: { title, description, category, location, payment_type, payment, duration, remote, skills, min_age, status: 'open' } });
  jobs[title] = rows[0].id;
}

// The student's accepted application and a short chat about it.
const bar = jobs['Pomoc za barem o víkendu'];
const apps = await call('GET', '/rest/v1/applications', { token: student.token, query: { select: 'id,job_id,status', job_id: `eq.${bar}` } });
let app = apps[0];
if (!app) {
  app = (await call('POST', '/rest/v1/applications', { token: student.token, prefer: 'return=representation',
    body: { job_id: bar, cover_message: 'Dobrý den, o víkendech mám čas a ráda pracuji s lidmi. Kávu umím připravit.' } }))[0];
}
if (app.status === 'pending') {
  await call('PATCH', '/rest/v1/applications', { token: cafe.token, prefer: 'return=minimal', query: { id: `eq.${app.id}` }, body: { status: 'accepted' } });
}
const convs = await call('GET', '/rest/v1/conversations', { token: cafe.token, query: { select: 'id', job_id: `eq.${bar}` } });
let conv = convs[0];
if (!conv) {
  const [a, b] = [cafe.id, student.id].sort();
  conv = (await call('POST', '/rest/v1/conversations', { token: cafe.token, prefer: 'return=representation',
    body: { user_a: a, user_b: b, job_id: bar } }))[0];
  for (const [who, text] of [
    [cafe, 'Dobrý den, Terezo, děkujeme za přihlášku. Můžete tuto sobotu od 9:00?'],
    [student, 'Dobrý den, ano, v sobotu v 9:00 tam budu.'],
    [cafe, 'Výborně. Ozvěte se u baru, ukážeme vám, jak to chodí.'],
  ]) {
    await call('POST', '/rest/v1/messages', { token: who.token, prefer: 'return=minimal', body: { conversation_id: conv.id, body: text } });
  }
}

// A second sample worker has applied to two of the café's jobs and waits for an
// answer (the employer footage accepts one per language), and the student has
// starred a few jobs.
for (const [title, note] of [
  ['Fotky jídel na Instagram', 'Dobrý den, fotím jídlo pro školní časopis a rád připravím i texty k příspěvkům.'],
  ['Úprava jídelního lístku v Canvě', 'Dobrý den, v Canvě dělám plakáty pro školu, pošlu vám dvě varianty.'],
]) {
  const mine = await call('GET', '/rest/v1/applications', { token: adam.token, query: { select: 'id', job_id: `eq.${jobs[title]}` } });
  if (!mine.length) {
    await call('POST', '/rest/v1/applications', { token: adam.token, prefer: 'return=minimal', body: { job_id: jobs[title], cover_message: note } });
  }
}
for (const title of ['Sázení cibulovin', 'Doučování angličtiny', 'Venčení psa po škole', 'Pomoc na vánočních trzích']) {
  await call('POST', '/rest/v1/saved_jobs', { token: student.token, prefer: 'resolution=merge-duplicates,return=minimal',
    query: { on_conflict: 'user_id,job_id' }, body: { user_id: student.id, job_id: jobs[title], deleted: false } });
}

const out = { password: PASSWORD, accounts: Object.fromEntries([cafe, garden, family, student, adam].map((a) => [a.key, { email: a.email, id: a.id }])), jobs };
console.log(JSON.stringify(out));
