// The account emails Supabase Auth sends (supabase/templates/*.html), pasted
// into the dashboard (Authentication -> Emails -> Templates) and wired into
// supabase/config.toml for the CLI. Checked as text: no browser, no stack.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const ROOT = fileURLToPath(new URL('../../../', import.meta.url));
const DIR = `${ROOT}supabase/templates/`;
const read = (f) => readFileSync(f, 'utf8');

// Template file -> what the apps need from it (see supabase/templates/README.md).
// confirmation: the link the website finishes (PKCE ?code= or the #fragment).
// recovery: the code the app and the website ask for; a link would only open
//   the site, which never stores tokens from a URL, so it has none.
// email_change: the link, sent to the current and the new address.
const TEMPLATES = {
  'confirmation.html': { config: 'confirmation', dashboard: 'Confirm signup', must: ['{{ .ConfirmationURL }}'], mustNot: ['{{ .Token }}'] },
  'recovery.html': { config: 'recovery', dashboard: 'Reset password', must: ['{{ .Token }}'], mustNot: ['{{ .ConfirmationURL }}'] },
  'email_change.html': { config: 'email_change', dashboard: 'Change email address', must: ['{{ .ConfirmationURL }}', '{{ .Email }}', '{{ .NewEmail }}'], mustNot: ['{{ .Token }}'] },
};
// The variables Supabase documents for email templates.
const ALLOWED_VARS = new Set(['.ConfirmationURL', '.Token', '.TokenHash', '.SiteURL', '.Email', '.NewEmail', '.Data', '.RedirectTo']);
const SAMPLE = {
  '.ConfirmationURL': 'https://example.supabase.co/auth/v1/verify?token=pkce_0123456789abcdef&type=signup&redirect_to=https://gigvanta.eu/',
  '.Token': '482913',
  '.TokenHash': '0123456789abcdef',
  '.SiteURL': 'https://gigvanta.eu/',
  '.Email': 'eva.novakova@example.com',
  '.NewEmail': 'eva.n@example.org',
  '.RedirectTo': 'https://gigvanta.eu/',
};
const render = (html) => html.replace(/\{\{\s*(\.[A-Za-z]+)\s*\}\}/g, (_, v) => SAMPLE[v] ?? '');

const VOID = new Set(['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', 'meta', 'source', 'track', 'wbr']);

/** Tokenises the HTML and checks every element is closed in order. Returns the tags. */
function parse(html) {
  const tags = [];
  const stack = [];
  const body = html.replace(/<!--[\s\S]*?-->/g, '');
  assert.match(body, /^\s*<!doctype html>/i, 'starts with <!doctype html>');
  const re = /<(\/?)([a-zA-Z][a-zA-Z0-9]*)((?:\s+[^\s=/>]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'>]+))?)*)\s*(\/?)>|<(?!!doctype)/gi;
  let m;
  while ((m = re.exec(body))) {
    if (m[2] === undefined) assert.fail(`stray "<" at ${body.slice(m.index, m.index + 40)}`);
    const [, close, rawName, attrText, selfClose] = m;
    const name = rawName.toLowerCase();
    if (close) {
      const open = stack.pop();
      assert.equal(open, name, `</${name}> closes <${open}>`);
      continue;
    }
    const attrs = {};
    for (const a of attrText.matchAll(/([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?/g)) {
      const key = a[1].toLowerCase();
      assert.ok(!(key in attrs), `<${name}> repeats ${key}`);
      attrs[key] = a[2] ?? a[3] ?? a[4] ?? '';
    }
    tags.push({ name, attrs });
    if (!VOID.has(name) && !selfClose) stack.push(name);
    if (name === 'style' || name === 'title') {
      const end = body.indexOf(`</${name}>`, re.lastIndex);
      assert.ok(end > 0, `<${name}> is closed`);
      re.lastIndex = end;
    }
  }
  assert.deepEqual(stack, [], 'every element is closed');
  return tags;
}

/** The text a person reads, without tags, styles or template variables. */
function visibleText(html) {
  return html
    .replace(/<!--[\s\S]*?-->/g, ' ')
    .replace(/<(style|title)[\s\S]*?<\/\1>/gi, ' ')
    .replace(/<[^>]+>/g, ' ')
    .replace(/\{\{[^}]*\}\}/g, ' ')
    .replace(/&nbsp;|&#8203;|&zwnj;|&#847;/g, ' ')
    .replace(/\s+/g, ' ');
}

const files = () => readdirSync(DIR).filter((f) => f.endsWith('.html')).sort();

test('one template per email the apps can trigger, and nothing else', () => {
  assert.deepEqual(files(), Object.keys(TEMPLATES).sort());
});

for (const [file, spec] of Object.entries(TEMPLATES)) {
  test(`${file}: has what the apps need, and only documented variables`, () => {
    const html = read(DIR + file);
    for (const v of spec.must) assert.ok(html.includes(v), `${file} has ${v}`);
    for (const v of spec.mustNot) assert.ok(!html.includes(v), `${file} has no ${v}`);
    const vars = [...html.matchAll(/\{\{(.*?)\}\}/g)].map((x) => x[1].trim());
    assert.ok(vars.length > 0);
    for (const v of vars) assert.ok(ALLOWED_VARS.has(v), `{{ ${v} }} is not a documented variable`);
    // Every {{ is part of a full {{ .Name }} (nothing half-written for Go to choke on).
    assert.equal(html.split('{{').length, vars.length + 1);
    assert.equal(html.split('}}').length, vars.length + 1);
  });

  test(`${file}: parses as HTML, under 30 KB`, () => {
    const html = read(DIR + file);
    assert.ok(statSync(DIR + file).size < 30 * 1024, `${file} is ${statSync(DIR + file).size} bytes`);
    const tags = parse(html);
    const names = tags.map((t) => t.name);
    for (const n of ['html', 'head', 'body', 'title']) assert.equal(names.filter((x) => x === n).length, 1, `one <${n}>`);
    assert.equal(tags.find((t) => t.name === 'html').attrs.lang, 'cs');
    assert.ok(tags.some((t) => t.name === 'meta' && (t.attrs.charset || '').toLowerCase() === 'utf-8'), 'utf-8');
    assert.ok(tags.some((t) => t.name === 'meta' && t.attrs.name === 'color-scheme'), 'declares color-scheme');
    assert.ok(tags.some((t) => t.attrs.lang === 'en'), 'the English part is marked lang="en"');
    // Rendered with sample values it still parses, and nothing is left unfilled.
    const filled = render(html);
    parse(filled);
    assert.ok(!filled.includes('{{'));
  });

  test(`${file}: no script, no tracking, no outside styles or fonts`, () => {
    const html = read(DIR + file);
    const tags = parse(html);
    assert.doesNotMatch(html, /<script|javascript:|<iframe|<form|<object|<embed/i);
    for (const t of tags) {
      for (const k of Object.keys(t.attrs)) assert.doesNotMatch(k, /^on/, `<${t.name} ${k}>`);
      assert.notEqual(t.name, 'link', 'no <link> (no outside stylesheet)');
    }
    assert.doesNotMatch(html, /@import|@font-face|url\s*\(|fonts\.googleapis|fonts\.gstatic/i);
    // Links go to the confirmation link or to the site itself, never through a tracker.
    for (const a of tags.filter((t) => t.name === 'a')) {
      const href = a.attrs.href;
      assert.ok(href === '{{ .ConfirmationURL }}' || /^https:\/\/gigvanta\.eu\/[^?#]*$/.test(href), `link ${href}`);
    }
    assert.doesNotMatch(html, /utm_|[?&](mc_|trk|track)/i);
    // Images: from the site, described, and never a 1x1 pixel.
    for (const img of tags.filter((t) => t.name === 'img')) {
      assert.match(img.attrs.src, /^https:\/\/gigvanta\.eu\//, `img src ${img.attrs.src}`);
      assert.ok((img.attrs.alt || '').trim().length > 0, `img ${img.attrs.src} has alt text`);
      assert.ok(Number(img.attrs.width) > 1 && Number(img.attrs.height) > 1, 'img has a real size');
    }
  });

  test(`${file}: styles inline; the one <style> only has the dark and narrow-screen rules`, () => {
    const html = read(DIR + file);
    const styles = [...html.matchAll(/<style[^>]*>([\s\S]*?)<\/style>/gi)].map((x) => x[1]);
    assert.ok(styles.length <= 1, 'at most one <style>');
    if (styles.length) {
      let css = styles[0].replace(/\/\*[\s\S]*?\*\//g, '');
      const queries = [];
      // Strip each @media { ... } block (one level of nested braces).
      css = css.replace(/@media([^{]*)\{((?:[^{}]*\{[^{}]*\})*[^{}]*)\}/g, (_, q) => { queries.push(q.trim()); return ''; });
      assert.equal(css.trim(), '', `rules outside @media: ${css.trim()}`);
      for (const q of queries) {
        assert.ok(/prefers-color-scheme:\s*dark/.test(q) || /max-width:\s*600px/.test(q), `unexpected @media ${q}`);
      }
      assert.ok(styles[0].length < 3000, 'the <style> stays small');
    }
    // Every visible block in the body carries its own style (clients drop <style>).
    const bodyHtml = html.slice(html.search(/<body/i));
    for (const t of parse(`<!doctype html>${bodyHtml.replace(/<\/html>\s*$/i, '')}`)) {
      if (['td', 'p', 'h1', 'h2', 'a', 'span', 'div'].includes(t.name)) {
        assert.ok((t.attrs.style || '').trim().length > 0, `<${t.name} class="${t.attrs.class || ''}"> has an inline style`);
      }
    }
  });

  test(`${file}: Czech first with vykání, then English; says who sent it and that it can be ignored`, () => {
    const html = read(DIR + file);
    const text = visibleText(html);
    // Informal (ty) forms that must never appear in the Czech text.
    const TY = ['ty', 'tě', 'tebe', 'tobě', 'tebou', 'ti', 'tvůj', 'tvoje', 'tvoji', 'tvá', 'tvou', 'tvého', 'tvému', 'tvém', 'tvým', 'tvých', 'tvé',
      'potvrď', 'klikni', 'klepni', 'zadej', 'otevři', 'ignoruj', 'změň', 'zvol', 'zkopíruj', 'použij', 'neposílej', 'neotvírej', 'přihlas',
      'jsi', 'máš', 'nemáš', 'můžeš', 'chceš', 'nežádal jsi', 'nežádala jsi', 'založil sis', 'sis'];
    for (const w of TY) {
      const re = new RegExp(`(?<![\\p{L}])${w}(?![\\p{L}])`, 'iu');
      assert.doesNotMatch(text, re, `informal "${w}" in ${file}`);
    }
    const cs = text.search(/[ěščřžýáíéůú]/i);
    const en = text.search(/\b(the|your|you)\b/i);
    assert.ok(cs >= 0 && en > cs, 'Czech comes before English');
    assert.match(text, /ignorujte/i, 'Czech: you can ignore this email');
    assert.match(text, /ignore this email/i, 'English: you can ignore this email');
    assert.match(text, /gigvanta\.eu/);
    assert.ok(text.includes('Gigvanta'));
    // The wordmark is there as text too, so the email works without images.
    assert.match(text, /gigvanta\s*\./);
  });
}

test('a button link always has the address written out below it', () => {
  for (const file of Object.keys(TEMPLATES)) {
    const html = read(DIR + file);
    if (!html.includes('{{ .ConfirmationURL }}')) continue;
    const asText = visibleText(html.replace(/\{\{ \.ConfirmationURL \}\}/g, 'CONFIRMATION_URL'));
    assert.match(asText, /CONFIRMATION_URL/, `${file} shows the link as text`);
  }
});

test('the recovery code says it expires', () => {
  const text = visibleText(read(`${DIR}recovery.html`));
  assert.match(text, /platí jednu hodinu/);
  assert.match(text, /valid for one hour/);
});

/** [auth.email.template.<name>] tables of supabase/config.toml -> {name: {subject, content_path}} */
function configTemplates() {
  const toml = read(`${ROOT}supabase/config.toml`);
  const out = {};
  for (const m of toml.matchAll(/^\[auth\.email\.template\.([a-z_]+)\]\n((?:(?!\[).*\n?)*)/gm)) {
    const entry = {};
    for (const kv of m[2].matchAll(/^(\w+)\s*=\s*"((?:[^"\\]|\\.)*)"/gm)) entry[kv[1]] = kv[2];
    out[m[1]] = entry;
  }
  return out;
}

/** The table in supabase/templates/README.md -> {file: {dashboard, subject}} */
function readmeTable() {
  const md = read(`${DIR}README.md`);
  const out = {};
  for (const m of md.matchAll(/^\|\s*([^|`]+?)\s*\|\s*`([a-z_]+\.html)`\s*\|\s*([^|]+?)\s*\|/gm)) {
    out[m[2]] = { dashboard: m[1], subject: m[3] };
  }
  return out;
}

test('config.toml and the README list every template with the same subject', () => {
  const cfg = configTemplates();
  const table = readmeTable();
  assert.deepEqual(Object.keys(cfg).sort(), Object.values(TEMPLATES).map((s) => s.config).sort());
  assert.deepEqual(Object.keys(table).sort(), Object.keys(TEMPLATES).sort());
  for (const [file, spec] of Object.entries(TEMPLATES)) {
    const c = cfg[spec.config];
    assert.equal(c.content_path, `./supabase/templates/${file}`);
    assert.equal(table[file].dashboard, spec.dashboard);
    assert.equal(table[file].subject, c.subject, `${file}: README and config.toml subjects`);
    // Czech first, then English, and short enough to read in an inbox list.
    const [cs, en, ...rest] = c.subject.split(' / ');
    assert.equal(rest.length, 0, c.subject);
    assert.match(cs, /[ěščřžýáíéůú]/i, `Czech first: ${c.subject}`);
    assert.doesNotMatch(en, /[ěščřžýáíéůú]/i, c.subject);
    assert.ok(c.subject.length <= 80, `${c.subject.length} characters: ${c.subject}`);
    assert.doesNotMatch(c.subject, /\{\{/, 'no variables in the subject');
  }
});

test('the backend README points to the template files instead of an inline snippet', () => {
  const md = read(`${ROOT}supabase/README.md`);
  assert.match(md, /`templates\/README\.md`/);
  assert.doesNotMatch(md, /<p>Your Gigvanta code/);
});
