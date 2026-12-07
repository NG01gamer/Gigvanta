// The bot-check page (check.html). The desktop app opens
//   check.html?port=<p>&state=<s>&lang=<cs|en>
// and listens on http://127.0.0.1:<p>/turnstile. When Cloudflare Turnstile
// passes, this page sends the browser there with the state and the token; the
// app then repeats its sign-in request with that token. Nothing else leaves the
// page, and it never sends the browser anywhere but 127.0.0.1.
(function () {
  'use strict';

  // Cloudflare's public test site keys. Only these may replace the real key
  // through ?sitekey= (for local testing against a test secret).
  var TEST_KEYS = ['1x00000000000000000000AA', '2x00000000000000000000AB', '1x00000000000000000000BB',
                   '2x00000000000000000000BB', '3x00000000000000000000FF'];
  var SCRIPT = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit&onload=gvTurnstileReady';

  var TEXT = {
    en: {
      title: "Check that you're not a bot",
      lede: 'Gigvanta asks for this when you sign in, sign up or reset your password. It takes a few seconds.',
      loading: 'Loading the check…',
      done: 'Done. Taking you back to Gigvanta…',
      badLink: "This link doesn't work. Go back to Gigvanta and sign in again to get a new one.",
      framed: "Open this page on its own: it doesn't work inside another website.",
      noKey: "The bot check isn't set up on this website yet. Go back to Gigvanta and try again later.",
      noScript: "The check couldn't load. Check your internet connection, then try again.",
      failed: "The check didn't work. Try again.",
      expired: 'The check ran out of time. Try again.',
      again: 'Try again'
    },
    cs: {
      title: 'Ověření, že nejste robot',
      lede: 'Gigvanta o to žádá při přihlášení, registraci nebo obnově hesla. Zabere to pár vteřin.',
      loading: 'Načítá se ověření…',
      done: 'Hotovo. Vracíme vás do Gigvanty…',
      badLink: 'Tento odkaz nefunguje. Vraťte se do Gigvanty a přihlaste se znovu, dostanete nový.',
      framed: 'Otevřete tuto stránku samostatně: uvnitř jiného webu nefunguje.',
      noKey: 'Ověření zatím na tomto webu není nastavené. Vraťte se do Gigvanty a zkuste to později.',
      noScript: 'Ověření se nepodařilo načíst. Zkontrolujte připojení k internetu a zkuste to znovu.',
      failed: 'Ověření se nepovedlo. Zkuste to znovu.',
      expired: 'Na ověření vypršel čas. Zkuste to znovu.',
      again: 'Zkusit znovu'
    }
  };

  var params = new URLSearchParams(location.search);
  var lang = params.get('lang');
  if (lang !== 'cs' && lang !== 'en')
    lang = /^cs\b/i.test(navigator.language || '') ? 'cs' : 'en';
  var t = TEXT[lang];

  var el = function (id) { return document.getElementById(id); };
  document.documentElement.lang = lang;
  document.title = lang === 'cs' ? 'Gigvanta: ověření' : 'Gigvanta bot check';
  el('title').textContent = t.title;
  el('lede').textContent = t.lede;
  el('again').textContent = t.again;

  function status(text) { el('status').textContent = text; }
  function problem(text, retry) {
    status('');
    el('problem').textContent = text;
    el('problem').hidden = false;
    el('again').hidden = !retry;
    if (retry) el('again').focus();
  }
  function clearProblem() {
    el('problem').hidden = true;
    el('problem').textContent = '';
    el('again').hidden = true;
  }

  // Inside another site's frame (the page can't forbid that itself: a meta
  // CSP has no frame-ancestors) it does nothing.
  if (window.top !== window.self) {
    problem(t.framed, false);
    return;
  }

  // The app's loopback port and its one-time secret, both strictly checked so
  // the redirect below can only ever be http://127.0.0.1:<number>/turnstile.
  var portText = params.get('port') || '';
  var port = /^[1-9][0-9]{3,4}$/.test(portText) ? Number(portText) : 0;
  var state = params.get('state') || '';
  if (!(port >= 1024 && port <= 65535) || !/^[0-9a-f]{64}$/.test(state)) {
    problem(t.badLink, false);
    return;
  }

  var meta = document.querySelector('meta[name="gigvanta:turnstile-site-key"]');
  var siteKey = ((meta && meta.getAttribute('content')) || '').trim();
  var override = params.get('sitekey');
  if (override && TEST_KEYS.indexOf(override) >= 0) siteKey = override;
  if (!siteKey) {
    problem(t.noKey, false);
    return;
  }

  var widget = null;
  var finished = false;

  function passed(token) {
    if (finished || !token) return;
    finished = true;
    clearProblem();
    status(t.done);
    location.replace('http://127.0.0.1:' + port + '/turnstile?state=' + state +
                     '&token=' + encodeURIComponent(token));
  }

  window.gvTurnstileReady = function () {
    status('');
    widget = window.turnstile.render(el('widget'), {
      sitekey: siteKey,
      language: lang,
      theme: 'auto',
      size: 'flexible',
      callback: passed,
      'error-callback': function () { problem(t.failed, true); return true; },
      'expired-callback': function () { problem(t.expired, true); },
      'timeout-callback': function () { problem(t.expired, true); }
    });
  };

  el('again').addEventListener('click', function () {
    clearProblem();
    if (widget !== null && window.turnstile) window.turnstile.reset(widget);
    else location.reload();   // the script itself didn't load
  });

  status(t.loading);
  var script = document.createElement('script');
  script.src = SCRIPT;
  script.onerror = function () { problem(t.noScript, true); };
  document.head.appendChild(script);
})();
