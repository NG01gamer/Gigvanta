-- Sending notification emails.
--
-- A short email tells someone that something on Gigvanta is waiting for them:
-- a new application, an answer to theirs, a message they haven't opened, or
-- news about their account. Each email is written in the database from the
-- notifications as they are now, Czech first, then English, and says nothing
-- other people wrote beyond a job title and, to adults only, a name.
--
-- Sending stays off until the owner runs select private.email_switch(true).
--
-- Additive only: new functions. No existing table changes, so apps that read
-- with select=* keep working. Every statement can run twice.

-- -----------------------------------------------------------------------------
-- 1. Which notifications are emailed, and where each email links
-- -----------------------------------------------------------------------------

-- The email group of a notification, or null for one that stays in the app
-- only. "title" is the exact English title the server writes. Only the
-- employer's own "Job hidden after reports" is emailed, not the applicants'
-- "Job on hold".
create or replace function private.email_group(p_kind text, p_title text)
returns text
language sql immutable
set search_path = ''
as $$
  select case
    when p_kind = 'application' and p_title = 'New application' then 'applications'
    when p_kind = 'application_status'
         and p_title in ('Application accepted', 'Application rejected', 'Place cancelled', 'Application closed')
      then 'applications'
    when p_kind = 'job_removed' and p_title = 'Job removed' then 'applications'
    when p_kind = 'message' then 'messages'
    when p_kind = 'verification'
         and p_title in ('Verification approved', 'Verification not approved', 'Verification request expired')
      then 'account'
    when p_kind = 'account_restricted' then 'account'
    when p_kind = 'job_hidden' and p_title = 'Job hidden after reports' then 'account'
  end;
$$;

-- Where one notification's email links, as the website's hrefFor
-- (website/js/core/notifText.js) links it; supabase/tests/fixtures/
-- email_links.json keeps the two the same. Always a website route ("#/…").
create or replace function private.email_link(p_kind text, p_title text, p_link_id uuid)
returns text
language sql immutable
set search_path = ''
as $$
  select case
    when p_kind = 'application' and p_link_id is not null then '#/my-jobs/' || p_link_id
    when p_kind = 'application_status' and p_link_id is not null then '#/job/' || p_link_id
    when p_kind = 'job_hidden' and p_link_id is not null
      then case when p_title = 'Job hidden after reports' then '#/my-jobs/' else '#/job/' end || p_link_id
    when p_kind = 'job_removed' then '#/applications'
    when p_kind = 'message' then '#/messages' || coalesce('/' || p_link_id, '')
    when p_kind = 'verification' then '#/verification'
    else '#/notifications'
  end;
$$;

-- Where an email about several things links: the group's own page.
create or replace function private.email_group_link(p_grp text, p_role text)
returns text
language sql immutable
set search_path = ''
as $$
  select case p_grp
    when 'applications' then case when p_role = 'employer' then '#/my-jobs' else '#/applications' end
    when 'messages' then '#/messages'
    else '#/notifications'
  end;
$$;

revoke all on function private.email_group(text, text) from public, anon, authenticated;
revoke all on function private.email_link(text, text, uuid) from public, anon, authenticated;
revoke all on function private.email_group_link(text, text) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. Who an email goes to, and who a notification is from
-- -----------------------------------------------------------------------------

-- The address to email, or null. Only an address that was proven: confirmed,
-- after a confirmation or an email change was really sent to it (accounts made
-- while confirmation was off never proved theirs). An email change proves the
-- address only once it is done: while one waits (email_change set), the old
-- address is still the one that was never proven. The website's emailFacts
-- (website/js/api/auth.js) uses the same rule. Domains that can never
-- receive mail (RFC 2606, RFC 6761) are skipped, as the website's
-- isReservedAddress (website/js/api/emailSettings.js) skips them.
create or replace function private.email_address(p_user uuid)
returns text
language sql stable
set search_path = ''
as $$
  select u.email
    from auth.users u
   where u.id = p_user
     and u.email_confirmed_at is not null
     and (u.confirmation_sent_at is not null
          or (u.email_change_sent_at is not null and coalesce(u.email_change, '') = ''))
     and coalesce(substring(lower(btrim(u.email)) from '@([^@]*)$'), 'localhost')
         !~ '(^|\.)(example\.(com|net|org)|example|test|invalid|localhost)$';
$$;

-- True when the account's birth year says 18 or over. No birth year (an
-- employer's account) is not adult: may_be_minor alone is false for those.
create or replace function private.email_adult(p_user uuid)
returns boolean
language sql stable
set search_path = ''
as $$
  select exists (select 1 from private.birth_year_floor f where f.user_id = p_user)
         and not private.may_be_minor(p_user);
$$;

-- The other person a notification is about, or null when there is none: who
-- applied, who wrote (the other member of the chat when the notification has
-- no actor), or the employer whose job answered an application.
create or replace function private.email_sender(p_kind text, p_actor uuid, p_link_id uuid, p_user uuid)
returns uuid
language sql stable
set search_path = ''
as $$
  select case p_kind
    when 'application' then p_actor
    when 'message' then coalesce(p_actor,
      (select case when c.user_a = p_user then c.user_b else c.user_a end
         from public.conversations c where c.id = p_link_id))
    when 'application_status' then (select j.employer_id from public.jobs j where j.id = p_link_id)
  end;
$$;

revoke all on function private.email_address(uuid) from public, anon, authenticated;
revoke all on function private.email_adult(uuid) from public, anon, authenticated;
revoke all on function private.email_sender(text, uuid, uuid, uuid) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 3. Names and job titles: text other people wrote
-- -----------------------------------------------------------------------------

-- A name or job title made safe for an email, or null when it must be left
-- out (the email then uses its line without it).
--
-- The text is first brought to its plain form (NFKC: fullwidth and
-- mathematical letters, ＠ and ． become their ASCII selves, a no-break space
-- a space). Characters that show nothing (zero-width, bidi, joiners,
-- variation selectors, tag characters, Hangul fillers) are dropped; control
-- characters, line breaks and other spaces become one space; the text is
-- trimmed.
--
-- Left out: text with no letter or digit left, and text that could pose as
-- a link or as Gigvanta. That check reads a skeleton of the text (Cyrillic,
-- Greek, Cherokee and Lisu capitals that look like Latin ones folded to
-- them before lower case, then small letters, small capitals and IPA
-- letters that look like Latin ones, ! and | read as i, look-alike dots,
-- @, colon and slash folded to the ASCII ones, every other sign removed so
-- nothing can sit inside a run): an @, ://, www, a letter-dot-letter run
-- such as xyz.cz, a letter or digit before a dot and two or more ASCII
-- letters ending a word (xyz1.cz), an IP address (four numbers with dots),
-- and the word gigvanta. For gigvanta the accents and spaces are taken
-- out, and any character that is not a-z may stand in for one of its
-- letters as long as at least four of the eight are the real ASCII ones
-- (6igvanta, Gigv4nta, letters of other scripts); names written wholly in
-- another script keep too few to match. Both the text as given and the
-- cleaned text are checked.
--
-- The dot rules also leave out some harmless text, which then gets the line
-- without it: 3.patro, company endings such as a.s. and s.r.o., and the
-- Catalan l·l (Gal·la).
--
-- What is kept is cut to p_max characters (ending in … when longer), and a
-- zero-width space after every . and @ stops mail clients making a link.
-- Callers use 60 for names and 80 for job titles.
create or replace function private.email_clean(p_text text, p_max int)
returns text
language sql immutable
set search_path = ''
as $$
  with t as (
    select normalize(p_text, NFKC) as raw
  ), c as (
    select t.raw,
           btrim(regexp_replace(regexp_replace(regexp_replace(t.raw,
             E'[\u00ad\u034f\u061c\u115f\u1160\u17b4\u17b5\u180b-\u180f\u200b-\u200f\u202a-\u202e'
               || E'\u2060-\u206f\u3164\ufe00-\ufe0f\ufeff\uffa0\ufff9-\ufffb\U0001bca0-\U0001bca3'
               || E'\U0001d173-\U0001d17a\U000e0000-\U000e007f\U000e0100-\U000e01ef]', '', 'g'),
             E'[[:cntrl:][:space:]\u00a0\u2028\u2029\u2800]', ' ', 'g'),
             ' {2,}', ' ', 'g')) as s
      from t
  ), k as (
    -- The skeleton. Capitals that look like Latin ones only as capitals
    -- (Cyrillic, Greek, Cherokee, Lisu) are folded before lower() turns them
    -- into small letters that look like something else; then small letters
    -- from other scripts, small capitals and IPA letters that look like Latin
    -- ones, ! and | (an i), and look-alike dots and slashes.
    select translate(lower(translate(v.x,
             E'АВЕЅІЈКМНОРСТУХҺ'
               || E'ӀԀԌԚԜѴ'
               || E'ΑΒΕΖΗΙΚΛΜΝΟΡΤΥΧ'
               || E'ᎪᎢᏙᏀᎥꓮꓲꓦꓠꓔꓖ',
             'abesijkmhopctyxh' || 'ldgqwv' || 'abezhikamnoptyx' || 'atvgiaivntg')),
             E'аеіорсухѕјһԁԛԝӏѵ'
               || E'αοινηκρτ'
               || E'ᴀʙᴄᴅᴇꜰɢʜɪᴊᴋʟᴍɴᴏ'
               || E'ᴘʀꜱᴛᴜᴠᴡʏᴢ'
               || E'ıɡʋɑ⍺ɐɩɨɲʈŧƫǥɠո!|'
               || E'。·‧⸱ꓸ∙⋅۔∕⁄',
             'aeiopcyxsjhdqwlv' || 'aoivnkpt' || 'abcdefghijklmno' || 'prstuvwyz'
               || 'igvaaaiintttggnii' || '........//') as k
      from c
     cross join lateral (values (c.raw), (c.s)) v(x)
  ), g as (
    -- For the gigvanta check: accents off, 1 and l read as i, spaces out,
    -- every other character that is not a-z one placeholder (#); once as it
    -- is and once with the punctuation taken out too.
    select k.k,
           regexp_replace(regexp_replace(b.b, '[[:space:]]', '', 'g'), '[^a-z]', '#', 'g') as w1,
           regexp_replace(regexp_replace(b.b, '[[:space:][:punct:]]', '', 'g'), '[^a-z]', '#', 'g') as w2
      from k
     cross join lateral (select translate(regexp_replace(normalize(k.k, NFD),
                           E'[̀-ͯ᪰-᫿᷀-᷿⃐-⃿︠-︯]', '', 'g'),
                           '1l', 'ii') as b) b
  )
  select case
    when p_text is null or c.s !~ '[[:alnum:]]' then null
    when exists (
      select 1 from g
       where regexp_replace(g.k, '[^[:alnum:][:space:].@:/]', '', 'g')
               ~ '(@|://|www|[[:alpha:]]\.[[:alpha:]]|[[:alnum:]]\.[a-z]{2,}\M|[[:digit:]]+\.[[:digit:]]+\.[[:digit:]]+\.[[:digit:]])'
          or regexp_replace(translate(lower(normalize(g.k, NFD)), '1l', 'ii'), '[^a-z]', '', 'g') ~ 'gigvanta'
          or exists (
            select 1
              from (values (g.w1), (g.w2)) w(x)
             cross join generate_series(1, char_length(w.x) - 7) i
             where substr(w.x, i, 8) ~ '^[g#][i#][g#][v#][a#][n#][t#][a#]$'
               and char_length(replace(substr(w.x, i, 8), '#', '')) >= 4)
    ) then null
    else regexp_replace(case when char_length(c.s) > p_max then left(c.s, p_max - 1) || '…' else c.s end,
                        '([.@])', '\1' || chr(8203), 'g')
  end
  from c;
$$;

-- Text escaped for HTML: & < > " and '.
create or replace function private.email_html(p_text text)
returns text
language sql immutable
set search_path = ''
as $$
  select replace(replace(replace(replace(replace(p_text,
           '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;'), '''', '&#39;');
$$;

revoke all on function private.email_clean(text, int) from public, anon, authenticated;
revoke all on function private.email_html(text) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 4. The wording and the look
-- -----------------------------------------------------------------------------

-- Every sentence of the emails, {key: {cs, en}}. Czech uses vykání. In an
-- item line {job} is a job title and {name} a person's name, both already
-- made safe (email_clean); a line has a twin without them (.nojob, or without
-- .named) for when they are left out. Subjects and the preheader never carry
-- either. "safety" is the chat's under-18 note (safety.note.minor on the
-- website) without its first sentence, said for the chat. A wording fix is a
-- later migration that replaces this function.
create or replace function private.email_texts()
returns jsonb
language sql immutable
set search_path = ''
as $fn$
  select $texts${
  "subject.application": {"cs": "Nová přihláška na Gigvantě", "en": "New application"},
  "subject.accepted": {"cs": "Vaše přihláška byla přijata", "en": "Your application was accepted"},
  "subject.rejected": {"cs": "Vaše přihláška nebyla přijata", "en": "Your application wasn't accepted"},
  "subject.cancelled": {"cs": "Vaše místo bylo zrušeno", "en": "Your place was cancelled"},
  "subject.closed": {"cs": "Vaše přihláška byla uzavřena", "en": "Your application was closed"},
  "subject.message": {"cs": "Máte novou zprávu na Gigvantě", "en": "You have a new message"},
  "subject.verification": {"cs": "K vašemu ověření na Gigvantě", "en": "About your verification"},
  "subject.restricted": {"cs": "K vašemu účtu na Gigvantě", "en": "About your Gigvanta account"},
  "subject.jobHidden": {"cs": "Vaše nabídka je pozastavená po nahlášení", "en": "Your job is on hold after reports"},
  "subject.many.applications": {"cs": "Novinky k vašim přihláškám", "en": "News about your applications"},
  "subject.many.messages": {"cs": "Máte nové zprávy na Gigvantě", "en": "You have new messages"},
  "subject.many.account": {"cs": "K vašemu účtu na Gigvantě", "en": "About your Gigvanta account"},
  "preheader": {"cs": "Něco na Gigvantě na vás čeká.", "en": "Something on Gigvanta is waiting for you."},
  "line.application": {"cs": "Nová přihláška na nabídku „{job}“.", "en": "New application for “{job}”."},
  "line.application.named": {"cs": "{name}: nová přihláška na nabídku „{job}“.", "en": "{name} applied for “{job}”."},
  "line.application.nojob": {"cs": "Nová přihláška na jednu z vašich nabídek.", "en": "A new application for one of your jobs."},
  "line.accepted": {"cs": "Vaše přihláška na „{job}“ byla přijata.", "en": "Your application for “{job}” was accepted."},
  "line.accepted.nojob": {"cs": "Jedna z vašich přihlášek byla přijata.", "en": "One of your applications was accepted."},
  "line.rejected": {"cs": "Vaše přihláška na „{job}“ nebyla přijata.", "en": "Your application for “{job}” wasn't accepted."},
  "line.rejected.nojob": {"cs": "Jedna z vašich přihlášek nebyla přijata.", "en": "One of your applications wasn't accepted."},
  "line.cancelled": {"cs": "Vaše místo v nabídce „{job}“ bylo zrušeno.", "en": "Your place on “{job}” was cancelled."},
  "line.cancelled.nojob": {"cs": "Jedno z vašich míst bylo zrušeno.", "en": "One of your places was cancelled."},
  "line.closed": {"cs": "Vaše přihláška na „{job}“ byla uzavřena.", "en": "Your application for “{job}” was closed."},
  "line.closed.nojob": {"cs": "Jedna z vašich přihlášek byla uzavřena.", "en": "One of your applications was closed."},
  "line.removed": {"cs": "Nabídku, na kterou jste se přihlásili, zaměstnavatel odstranil, a tak byla vaše přihláška uzavřena.", "en": "A job you applied for was removed by the employer, so your application was closed."},
  "line.message.named": {"cs": "{name}: nová zpráva v chatu.", "en": "A new message from {name}."},
  "line.message": {"cs": "Nová zpráva v jednom z vašich chatů.", "en": "A new message in one of your chats."},
  "line.verification": {"cs": "Máme pro vás rozhodnutí o ověření.", "en": "There's news about your verification."},
  "line.restricted": {"cs": "Na vašem účtu je teď omezení.", "en": "There's a limit on your account now."},
  "line.jobHidden": {"cs": "Vaše nabídka „{job}“ je po nahlášení pozastavená, dokud ji neposoudí moderátor.", "en": "Your job “{job}” is on hold after reports until a moderator has reviewed it."},
  "line.jobHidden.nojob": {"cs": "Jedna z vašich nabídek je po nahlášení pozastavená, dokud ji neposoudí moderátor.", "en": "One of your jobs is on hold after reports until a moderator has reviewed it."},
  "more": {"cs": "a další ({n})", "en": "and {n} more"},
  "button": {"cs": "Otevřít na Gigvantě", "en": "Open on Gigvanta"},
  "orApp": {"cs": "nebo otevřete aplikaci Gigvanta", "en": "or open the Gigvanta app"},
  "safety": {"cs": "Držte se tématu práce a zůstaňte na Gigvantě: nesdílejte svou adresu, fotky ani jiné aplikace, nikdy nic neplaťte, scházejte se jen na veřejných místech a řekněte o tom rodiči nebo jinému dospělému, kterému věříte. Pokud vám něco nesedí, použijte v chatu Nahlásit nebo Zablokovat.", "en": "Keep it about the job and on Gigvanta: don't share your address, photos or other apps, never pay anything, meet only in public, and tell a parent or another adult you trust. If anything feels wrong, use Report or Block in the chat."},
  "footer.why": {"cs": "Tento e-mail dostáváte, protože máte účet na Gigvantě.", "en": "You get this email because you have a Gigvanta account."},
  "footer.stop": {"cs": "Zrušit tyto e-maily", "en": "Stop these emails"},
  "footer.choose": {"cs": "Vybrat, které e-maily dostáváte", "en": "Choose which emails you get"},
  "footer.privacy": {"cs": "Soukromí", "en": "Privacy"},
  "footer.noreply": {"cs": "Je to automatická zpráva, neodpovídejte na ni prosím.", "en": "This is an automatic message, so please don't reply to it."}
}$texts$::jsonb;
$fn$;

-- The account emails' wrapper (supabase/templates/confirmation.html) around
-- the email's own rows: head (with {{title}} and {{preheader}}), then
-- the rows, foot_open, the footer paragraphs, foot_close.
-- generated by node supabase/tools/email_wrapper.mjs
create or replace function private.email_wrapper()
returns jsonb
language sql immutable
set search_path = ''
as $fn$
  select jsonb_build_object(
'head', $wrap$<!doctype html>
<html lang="cs">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="supported-color-schemes" content="light dark">
<meta name="x-apple-disable-message-reformatting">
<title>{{title}}</title>
<style>
  table, td, p, a, span, h1, h2 { mso-ascii-font-family: Arial !important; mso-hansi-font-family: Arial !important; }
  a[x-apple-data-detectors] { color: inherit !important; text-decoration: none !important; font-size: inherit !important; font-family: inherit !important; font-weight: inherit !important; line-height: inherit !important; }
  @media (prefers-color-scheme: dark) {
    .gv-page { background-color: #111310 !important; }
    .gv-card { background-color: #292D27 !important; border-color: #2E332C !important; }
    .gv-text { color: #F2F3EC !important; }
    .gv-muted { color: #ABB1A4 !important; }
    .gv-faint { color: #9DA396 !important; }
    .gv-rule { border-color: #2E332C !important; }
    .gv-accent { color: #C5F653 !important; }
    .gv-box { background-color: #32372F !important; border-color: #2E332C !important; }
    .gv-btn { border-color: #C5F653 !important; }
    .gv-btn2 { border-color: #F2F3EC !important; }
    .gv-btn2 a { color: #F2F3EC !important; }
  }
  @media (max-width: 600px) {
    .gv-outer { padding: 20px 10px !important; }
    .gv-pad { padding-left: 22px !important; padding-right: 22px !important; }
    .gv-h1 { font-size: 24px !important; }
    .gv-code { font-size: 30px !important; letter-spacing: 5px !important; }
  }
</style>
</head>
<body class="gv-page" style="margin:0;padding:0;width:100%;background-color:#F5F5EF;-webkit-text-size-adjust:100%;-ms-text-size-adjust:100%;">
<div style="display:none;max-height:0;max-width:0;overflow:hidden;opacity:0;mso-hide:all;font-size:1px;line-height:1px;color:#F5F5EF;">{{preheader}}&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;</div>
<table role="presentation" class="gv-page" width="100%" cellpadding="0" cellspacing="0" border="0" style="background-color:#F5F5EF;">
<tr><td class="gv-outer" align="center" style="padding:36px 16px;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;">
<tr><td style="font-size:0;line-height:0;"></td><td width="560" style="width:560px;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;max-width:560px;">
<tr><td style="padding:0 4px 20px 4px;">
<table role="presentation" cellpadding="0" cellspacing="0" border="0">
<tr>
<td style="padding:0 10px 0 0;vertical-align:middle;"><img src="https://gigvanta.eu/img/apple-touch-icon.png" width="32" height="32" alt="Gigvanta" style="display:block;width:32px;height:32px;border:0;border-radius:7px;font-family:'Inter', -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif;font-size:10px;color:#50564C;"></td>
<td class="gv-text" style="vertical-align:middle;font-family:'Space Grotesk', 'Inter', -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif;font-size:24px;line-height:28px;font-weight:700;letter-spacing:-0.5px;color:#111310;">gigvanta<span class="gv-accent" style="color:#4A6400;">.</span></td>
</tr></table>
</td></tr>
<tr><td class="gv-card" style="background-color:#FFFFFF;border:1px solid #E2E2D9;border-radius:12px;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">
$wrap$,
'foot_open', $wrap$</table>
</td></tr>
<tr><td class="gv-faint" style="padding:20px 8px 0 8px;font-family:'Inter', -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif;font-size:12px;line-height:1.55;color:#62675C;">
$wrap$,
'foot_close', $wrap$</td></tr>
</table>
</td><td style="font-size:0;line-height:0;"></td></tr></table>
</td></tr>
</table>
</body>
</html>
$wrap$);
$fn$;
-- end of generated part

revoke all on function private.email_texts() from public, anon, authenticated;
revoke all on function private.email_wrapper() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 5. One email
-- -----------------------------------------------------------------------------

-- One email to p_to about p_items (an array of {kind, title, link_id, job,
-- name}, job and name already made safe by email_clean, null to leave out),
-- as the body of one email in Resend's batch: {from, to, subject, html, text,
-- headers}. Czech first, then English, then the footer in both. One item
-- links to itself, several to the group's page; up to 10 lines, then "and
-- n more". A message email to someone who may be under 18 carries the safety
-- line. The stop link is signed for p_user (for nobody when null: a test
-- email). Every value put into the HTML is escaped.
create or replace function private.email_compose(p_to text, p_grp text, p_role text, p_items jsonb,
                                                  p_minor boolean, p_user uuid)
returns jsonb
language plpgsql stable
set search_path = ''
as $$
declare
  c_site    constant text := 'https://gigvanta.eu/';
  c_font    constant text := $f$'Inter', -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif$f$;
  c_heading constant text := $f$'Space Grotesk', 'Inter', -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif$f$;
  v_t       jsonb := private.email_texts();
  v_w       jsonb := private.email_wrapper();
  v_count   int := coalesce(jsonb_array_length(p_items), 0);
  v_first   jsonb := p_items -> 0;
  v_subject text;
  v_link    text;
  v_stop    text;
  v_choose  text := c_site || '#/settings/emails';
  v_privacy text := c_site || '#/privacy';
  v_lines   jsonb := '[]';
  v_item    jsonb;
  v_base    text;
  v_key     text;
  v_lang    text;
  v_line    text;
  v_html    text := '';
  v_text    text[] := '{}';
  v_foot    text := '';
  v_p       text;
  v_muted   text;
  v_faint   text;
  v_a       text;
  i         int;
begin
  if v_count = 0 or p_grp is null or p_grp not in ('applications', 'messages', 'account') then
    raise exception 'email_compose: no items, or an unknown group';
  end if;

  -- The item lines, chosen per item: without the job when it was left out,
  -- with the name when there is one and the line has a named twin.
  for v_item in select e.value from jsonb_array_elements(p_items) with ordinality e order by e.ordinality limit 10 loop
    v_base := 'line.' || case v_item ->> 'kind'
      when 'application' then 'application'
      when 'application_status' then case v_item ->> 'title'
        when 'Application accepted' then 'accepted' when 'Application rejected' then 'rejected'
        when 'Place cancelled' then 'cancelled' when 'Application closed' then 'closed' end
      when 'job_removed' then 'removed'
      when 'message' then 'message'
      when 'verification' then 'verification'
      when 'account_restricted' then 'restricted'
      when 'job_hidden' then 'jobHidden'
    end;
    v_key := case
      when v_item ->> 'job' is null and v_t ? (v_base || '.nojob') then v_base || '.nojob'
      when v_item ->> 'name' is not null and v_t ? (v_base || '.named') then v_base || '.named'
      else v_base
    end;
    if v_key is null or not v_t ? v_key then
      raise exception 'email_compose: no line for %/%', v_item ->> 'kind', v_item ->> 'title';
    end if;
    -- Placeholders become control characters first, so a name or a title
    -- holding "{job}" or "{name}" is never filled in again.
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'cs', replace(replace(replace(replace(v_t -> v_key ->> 'cs', '{job}', chr(1)), '{name}', chr(2)),
                            chr(2), coalesce(v_item ->> 'name', '')), chr(1), coalesce(v_item ->> 'job', '')),
      'en', replace(replace(replace(replace(v_t -> v_key ->> 'en', '{job}', chr(1)), '{name}', chr(2)),
                            chr(2), coalesce(v_item ->> 'name', '')), chr(1), coalesce(v_item ->> 'job', ''))));
  end loop;

  if v_count = 1 then
    v_key := 'subject.' || substring(v_key from '^line\.([A-Za-z]+)');
    if v_key = 'subject.removed' then v_key := 'subject.closed'; end if;
    v_link := c_site || private.email_link(v_first ->> 'kind', v_first ->> 'title', (v_first ->> 'link_id')::uuid);
  else
    v_key := 'subject.many.' || p_grp;
    v_link := c_site || private.email_group_link(p_grp, p_role);
  end if;
  if not v_t ? v_key then
    raise exception 'email_compose: no subject %', v_key;
  end if;
  v_subject := (v_t -> v_key ->> 'cs') || ' / ' || (v_t -> v_key ->> 'en');
  v_stop := c_site || '#/email-off?t='
            || private.email_stop_token(coalesce(p_user, '00000000-0000-0000-0000-000000000000'::uuid))
            || '&g=' || p_grp;

  -- The look of supabase/templates/confirmation.html.
  v_p := '<p class="gv-text" style="margin:0 0 12px 0;font-family:' || c_font
         || ';font-size:16px;line-height:1.55;color:#111310;">';
  v_muted := '<p class="gv-muted" style="margin:0 0 20px 0;font-family:' || c_font
             || ';font-size:14px;line-height:1.55;color:#50564C;">';
  v_faint := '<p class="gv-faint" style="margin:0 0 8px 0;font-family:' || c_font
             || ';font-size:12px;line-height:1.55;color:#62675C;"';
  v_a := '" target="_blank" class="gv-faint" style="color:#62675C;text-decoration:underline;">';

  foreach v_lang in array array['cs', 'en'] loop
    if v_lang = 'cs' then
      v_html := v_html || '<tr><td class="gv-pad" style="padding:36px 36px 12px 36px;">' || chr(10)
        || '<h1 class="gv-text gv-h1" style="margin:0 0 16px 0;font-family:' || c_heading
        || ';font-size:28px;line-height:1.15;font-weight:700;letter-spacing:-0.5px;color:#111310;">'
        || private.email_html(v_t -> v_key ->> 'cs') || '</h1>' || chr(10);
    else
      v_html := v_html
        || '<tr><td class="gv-pad" style="padding:8px 36px 0 36px;"><table role="presentation" width="100%" '
        || 'cellpadding="0" cellspacing="0" border="0">' || chr(10)
        || '<tr><td class="gv-rule" style="border-top:1px solid #E2E2D9;font-size:1px;line-height:1px;height:1px;">'
        || '&nbsp;</td></tr></table>' || chr(10) || '</td></tr>' || chr(10)
        || '<tr><td class="gv-pad" lang="en" style="padding:28px 36px 24px 36px;">' || chr(10)
        || '<h2 class="gv-text" style="margin:0 0 16px 0;font-family:' || c_heading
        || ';font-size:24px;line-height:1.15;font-weight:700;letter-spacing:-0.5px;color:#111310;">'
        || private.email_html(v_t -> v_key ->> 'en') || '</h2>' || chr(10);
      v_text := v_text || array['', '---', ''];
    end if;
    v_text := v_text || array[v_t -> v_key ->> v_lang, ''];

    for i in 0 .. jsonb_array_length(v_lines) - 1 loop
      v_line := v_lines -> i ->> v_lang;
      v_html := v_html || v_p || private.email_html(v_line) || '</p>' || chr(10);
      v_text := v_text || (case when v_count > 1 then '- ' else '' end || v_line);
    end loop;
    if v_count > 10 then
      v_line := replace(v_t -> 'more' ->> v_lang, '{n}', (v_count - 10)::text);
      v_html := v_html || v_p || private.email_html(v_line) || '</p>' || chr(10);
      v_text := v_text || v_line;
    end if;

    v_html := v_html
      || '<table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:4px 0 12px 0;">' || chr(10)
      || case when v_lang = 'cs'
           then '<tr><td class="gv-btn" bgcolor="#C5F653" style="mso-padding-alt:13px 24px;background-color:#C5F653;'
                || 'border:1px solid #9CC52F;border-radius:8px;">'
           else '<tr><td class="gv-btn2" style="mso-padding-alt:13px 24px;border:1px solid #111310;border-radius:8px;">'
         end
      || '<a href="' || private.email_html(v_link) || '" target="_blank" style="display:inline-block;padding:13px 24px;'
      || 'font-family:' || c_font || ';font-size:16px;font-weight:600;line-height:20px;color:#111310;'
      || 'text-decoration:none;border-radius:8px;">' || private.email_html(v_t -> 'button' ->> v_lang)
      || '&nbsp;&rarr;</a></td></tr></table>' || chr(10)
      || v_muted || private.email_html(v_t -> 'orApp' ->> v_lang) || '</p>' || chr(10);
    v_text := v_text || array['', (v_t -> 'button' ->> v_lang) || ': ' || v_link, v_t -> 'orApp' ->> v_lang];

    if p_minor and p_grp = 'messages' then
      v_html := v_html || v_p || private.email_html(v_t -> 'safety' ->> v_lang) || '</p>' || chr(10);
      v_text := v_text || array['', v_t -> 'safety' ->> v_lang];
    end if;
    v_html := v_html || '</td></tr>' || chr(10);

    v_foot := v_foot || v_faint || case when v_lang = 'en' then ' lang="en"' else '' end || '>'
      || private.email_html(v_t -> 'footer.why' ->> v_lang) || ' '
      || '<a href="' || private.email_html(v_stop) || v_a || private.email_html(v_t -> 'footer.stop' ->> v_lang)
      || '</a> &middot; <a href="' || private.email_html(v_choose) || v_a
      || private.email_html(v_t -> 'footer.choose' ->> v_lang)
      || '</a> &middot; <a href="' || private.email_html(v_privacy) || v_a
      || private.email_html(v_t -> 'footer.privacy' ->> v_lang) || '</a>. '
      || private.email_html(v_t -> 'footer.noreply' ->> v_lang) || '</p>' || chr(10);
  end loop;

  v_text := v_text || array['', '---', ''];
  foreach v_lang in array array['cs', 'en'] loop
    v_text := v_text || array[
      v_t -> 'footer.why' ->> v_lang,
      (v_t -> 'footer.stop' ->> v_lang) || ': ' || v_stop,
      (v_t -> 'footer.choose' ->> v_lang) || ': ' || v_choose,
      (v_t -> 'footer.privacy' ->> v_lang) || ': ' || v_privacy,
      v_t -> 'footer.noreply' ->> v_lang,
      ''];
  end loop;

  return jsonb_build_object(
    'from', (select c.from_address from private.email_config c where c.id),
    'to', jsonb_build_array(p_to),
    'subject', v_subject,
    'html', replace(replace(v_w ->> 'head', '{{title}}', 'Gigvanta'), '{{preheader}}',
                    private.email_html((v_t -> 'preheader' ->> 'cs') || ' / ' || (v_t -> 'preheader' ->> 'en')))
            || v_html || (v_w ->> 'foot_open') || v_foot || (v_w ->> 'foot_close'),
    'text', array_to_string(v_text, chr(10)),
    'headers', jsonb_build_object('List-Unsubscribe', '<' || v_stop || '>'));
end;
$$;

revoke all on function private.email_compose(text, text, text, jsonb, boolean, uuid) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 6. The items of an email, from the data as it is now
-- -----------------------------------------------------------------------------

-- The notifications p_ids of p_user as email items {kind, title, link_id, job,
-- name}, oldest first. All messages of one chat are one item (the oldest).
-- job: the job's title as it is now (made safe), for the kinds that link to a
-- job; none once the job is gone, and none for a removed job. name: only for
-- an adult recipient, the current display name (made safe) of whoever applied
-- or wrote. title: the notification's fixed title, which picks the line and
-- the link; none for a message, whose title names the sender. Nothing else
-- written by people (a notification's body, a message) is ever read here.
create or replace function private.email_items_for(p_user uuid, p_ids uuid[])
returns jsonb
language sql stable
set search_path = ''
as $$
  with n as (
    select n.id, n.kind, n.title, n.link_id, n.actor_id, n.created_at,
           row_number() over (partition by n.kind = 'message' and n.link_id is not null,
                                           case when n.kind = 'message' then coalesce(n.link_id, n.id) else n.id end
                              order by n.created_at, n.id) as rn
      from public.notifications n
     where n.user_id = p_user
       and n.id = any (p_ids)
  ), adult as (
    select private.email_adult(p_user) as yes
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', n.kind,
           'title', case when n.kind <> 'message' then n.title end,
           'link_id', n.link_id,
           'job', case when n.kind in ('application', 'application_status', 'job_hidden')
                       then private.email_clean((select j.title from public.jobs j where j.id = n.link_id), 80) end,
           'name', case when a.yes and n.kind in ('application', 'message')
                        then private.email_clean((select p.display_name from public.profiles p
                                                   where p.id = private.email_sender(n.kind, n.actor_id, n.link_id,
                                                                                     p_user)), 60) end)
         order by n.created_at, n.id), '[]'::jsonb)
    from n cross join adult a
   where n.rn = 1;
$$;

revoke all on function private.email_items_for(uuid, uuid[]) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 7. Planning: which notifications wait, and when a group is due
-- -----------------------------------------------------------------------------

-- The notifications that wait for an email at p_now: unread, of a kind that is
-- emailed, made after sending was switched on and in the last 3 days (and not
-- after p_now), in no email yet, not from someone either side has blocked, to
-- a proven address, in a group the person has not turned off. A message whose
-- chat is gone (removed with its sender's account) has nothing to open. A chat
-- already named in an email waits until the person opens it: while one of its
-- message notifications in a sent email is unread, later ones are left out.
create or replace function private.email_candidates(p_now timestamptz)
returns table(notification_id uuid, user_id uuid, grp text, created_at timestamptz)
language sql stable
set search_path = ''
as $$
  select n.id, n.user_id, g.grp, n.created_at
    from private.email_config c
    join public.notifications n
      on not n.read
     and n.created_at > c.sending_since
     and n.created_at > p_now - interval '3 days'
     and n.created_at <= p_now
   cross join lateral (select private.email_group(n.kind, n.title) as grp) g
   where c.id
     and g.grp is not null
     and not exists (select 1 from private.email_items i where i.notification_id = n.id)
     and not exists (select 1 from public.email_settings s
                      where s.user_id = n.user_id
                        and case g.grp when 'applications' then s.applications
                                       when 'messages' then s.messages
                                       else s.account end = 'off')
     and coalesce(not public.is_blocked(n.user_id,
                                        private.email_sender(n.kind, n.actor_id, n.link_id, n.user_id)), true)
     and (n.kind <> 'message' or n.link_id is null
          or (exists (select 1 from public.conversations cv where cv.id = n.link_id)
              and not exists (select 1
                                from public.notifications m
                                join private.email_items i on i.notification_id = m.id
                                join private.emails e on e.id = i.email_id
                               where m.user_id = n.user_id
                                 and m.kind = 'message'
                                 and m.link_id = n.link_id
                                 and not m.read
                                 and e.state in ('sending', 'sent'))))
     and private.email_address(n.user_id) is not null;
$$;

revoke all on function private.email_candidates(timestamptz) from public, anon, authenticated;

-- The emails due at p_now, one row per person and group, most urgent first
-- (account, messages, applications; oldest first within each). A group is
-- eligible when its oldest waiting notification has waited long enough
-- (applications 10 minutes, messages 15, account 5), it is not quiet hours
-- (21:00 to 07:00 in Prague) and that group's last email went 3 hours ago or
-- more (account: 1 hour). An eligible group is due while the person's emails
-- this Prague day plus its place among their eligible groups stays within 6,
-- so two groups chosen in one run count, and a group that is not eligible yet
-- never takes a place. notification_ids holds everything the group has
-- waiting, also what has not waited long enough on its own.
create or replace function private.email_due(p_now timestamptz)
returns table(user_id uuid, grp text, notification_ids uuid[], oldest timestamptz, priority int)
language sql stable
set search_path = ''
as $$
  with groups as (
    select c.user_id, c.grp,
           array_agg(c.notification_id order by c.created_at, c.notification_id) as notification_ids,
           min(c.created_at) as oldest,
           case c.grp when 'account' then 1 when 'messages' then 2 else 3 end as priority
      from private.email_candidates(p_now) c
     group by c.user_id, c.grp
  ), eligible as (
    select g.*,
           row_number() over (partition by g.user_id order by g.priority, g.oldest) as place
      from groups g
     where extract(hour from p_now at time zone 'Europe/Prague') between 7 and 20
       and p_now - g.oldest >= case g.grp when 'applications' then interval '10 minutes'
                                          when 'messages' then interval '15 minutes'
                                          else interval '5 minutes' end
       and not exists (select 1 from private.emails e
                        where e.user_id = g.user_id
                          and e.grp = g.grp
                          and e.state in ('sending', 'sent')
                          and e.created_at > p_now - case g.grp when 'account' then interval '1 hour'
                                                                 else interval '3 hours' end)
  ), today as (
    select date_trunc('day', p_now at time zone 'Europe/Prague') at time zone 'Europe/Prague' as starts,
           (date_trunc('day', p_now at time zone 'Europe/Prague') + interval '1 day') at time zone 'Europe/Prague'
             as ends
  )
  select el.user_id, el.grp, el.notification_ids, el.oldest, el.priority
    from eligible el cross join today t
   where el.place + (select count(*) from private.emails e
                      where e.user_id = el.user_id
                        and e.state in ('sending', 'sent')
                        and e.created_at >= t.starts
                        and e.created_at < t.ends) <= 6
   order by el.priority, el.oldest, el.user_id;
$$;

revoke all on function private.email_due(timestamptz) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 8. Quota: room left at Resend
-- -----------------------------------------------------------------------------

-- The emails that left in the p_span before p_now: ours (sending or sent,
-- test emails too) and the account emails Auth sent (confirmation and
-- password reset once each, a secure email change twice: one to each
-- address). Auth keeps only the latest time of each per person, so the
-- second number undercounts; the reserve covers that. It also covers emails
-- that may have gone out but are no longer counted: those of a deleted
-- account (its rows go with it); those failed after a time-out, no answer,
-- six hours of waiting (stale), at night (a retry closed at 21:00) or with
-- an answer that could not be read (internal), which Resend may still have
-- sent; and the others in a batch closed unanswered because someone in it
-- deleted their account (account_deleted), whose request was already
-- posted.
create or replace function private.email_counts(p_now timestamptz, p_span interval)
returns table(sent bigint, account bigint)
language sql stable
set search_path = ''
as $$
  select (select count(*) from private.emails e
           where e.state in ('sending', 'sent')
             and e.created_at > p_now - p_span and e.created_at <= p_now),
         (select count(*) filter (where u.confirmation_sent_at > p_now - p_span and u.confirmation_sent_at <= p_now)
                 + count(*) filter (where u.recovery_sent_at > p_now - p_span and u.recovery_sent_at <= p_now)
                 + 2 * count(*) filter (where u.email_change_sent_at > p_now - p_span
                                          and u.email_change_sent_at <= p_now)
            from auth.users u);
$$;

-- How many more notification emails Resend's plan has room for at p_now, or
-- null when both limits are null (no limit). For the last 24 hours and the
-- last 31 days: the limit, less the reserve kept for account emails, less
-- the emails sent in that time (email_counts). The smaller side wins; never
-- below 0.
create or replace function private.email_quota_left(p_now timestamptz)
returns int
language sql stable
set search_path = ''
as $$
  select case when c.daily_limit is null and c.monthly_limit is null then null
              else greatest(0, least(c.daily_limit - c.daily_reserve - d.sent - d.account,
                                     c.monthly_limit - c.monthly_reserve - m.sent - m.account))::int
         end
    from private.email_config c
   cross join private.email_counts(p_now, interval '24 hours') d
   cross join private.email_counts(p_now, interval '31 days') m
   where c.id;
$$;

revoke all on function private.email_counts(timestamptz, interval) from public, anon, authenticated;
revoke all on function private.email_quota_left(timestamptz) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 9. Sending: the minute run
-- -----------------------------------------------------------------------------

-- What stops emails from going out at p_now, in words for the owner; empty
-- when nothing does. pg_net, cron and Vault are named only inside plpgsql
-- bodies, which are read when they run, so this file applies without them.
create or replace function private.email_missing(p_now timestamptz default now())
returns text[]
language plpgsql stable
set search_path = ''
as $$
declare
  v_config  private.email_config;
  v_missing text[] := '{}';
  v_key     text;
begin
  select * into v_config from private.email_config c where c.id;
  if not exists (select 1 from pg_catalog.pg_proc f join pg_catalog.pg_namespace n on n.oid = f.pronamespace
                  where n.nspname = 'net' and f.proname = 'http_post') then
    v_missing := v_missing || 'pg_net is missing'::text;
  end if;
  if not coalesce(v_config.sending, false) then
    v_missing := v_missing || 'sending is off'::text;
  end if;
  if to_regclass('vault.decrypted_secrets') is not null then
    select s.decrypted_secret into v_key from vault.decrypted_secrets s where s.name = 'gigvanta_resend_key';
  end if;
  if nullif(btrim(v_key), '') is null then
    v_missing := v_missing || 'Vault secret gigvanta_resend_key is missing'::text;
  end if;
  if v_config.paused_reason is not null then
    v_missing := v_missing
      || ('paused (' || v_config.paused_reason || '): run select private.email_switch(true) once it is fixed');
  end if;
  if v_config.paused_until > p_now then
    v_missing := v_missing || ('paused until ' || v_config.paused_until::text);
  end if;
  return v_missing;
end;
$$;

-- Posts batch p_batch's payload to Resend's batch endpoint. The key is read
-- from Vault on every call and never stored with the batch; the batch id is
-- the Idempotency-Key, so a retry of the same payload is never sent twice.
-- Permissive validation: Resend sends the emails it accepts and names the
-- ones it refused. pg_net sends the request once the transaction commits.
create or replace function private.email_post(p_batch uuid, p_now timestamptz)
returns bigint
language plpgsql volatile
set search_path = ''
as $$
declare
  v_config  private.email_config;
  v_key     text;
  v_payload jsonb;
  v_id      bigint;
begin
  select * into v_config from private.email_config c where c.id;
  select s.decrypted_secret into v_key from vault.decrypted_secrets s where s.name = 'gigvanta_resend_key';
  select b.payload into v_payload from private.email_batches b where b.id = p_batch;
  v_id := net.http_post(
    url := rtrim(v_config.api_url, '/') || '/emails/batch',
    body := v_payload,
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'Authorization', 'Bearer ' || btrim(v_key),
                                  'Idempotency-Key', p_batch::text,
                                  'x-batch-validation', 'permissive'),
    timeout_milliseconds := v_config.request_timeout_ms);
  update private.email_batches b
     set net_request_id = v_id, attempts = b.attempts + 1, posted_at = p_now, state = 'waiting',
         next_try_at = null
   where b.id = p_batch;
  return v_id;
end;
$$;

-- Text as JSON, or null when it isn't JSON (a proxy's HTML error page, an
-- empty body): an answer that can't be read never stops the run.
create or replace function private.email_json(p_text text)
returns jsonb
language plpgsql immutable
set search_path = ''
as $$
begin
  return p_text::jsonb;
exception when others then
  return null;
end;
$$;

-- Closes a batch: its payload (addresses and content) is cleared, and the
-- emails it still has in "sending" get p_error when one is given.
create or replace function private.email_close(p_batch uuid, p_state text, p_error text)
returns void
language plpgsql volatile
set search_path = ''
as $$
begin
  update private.email_batches b
     set payload = null, state = p_state, next_try_at = null
   where b.id = p_batch;
  if p_error is not null then
    update private.emails e
       set state = 'failed', error = p_error, updated_at = now()
     where e.batch_id = p_batch and e.state = 'sending';
  end if;
end;
$$;

-- A batch that got no usable answer: tried again with the same payload and
-- Idempotency-Key 1, 5, 15 and 60 minutes after attempts 1 to 4; after the
-- fifth it is given up and its emails fail with p_error.
create or replace function private.email_retry_later(p_batch uuid, p_now timestamptz, p_error text)
returns void
language plpgsql volatile
set search_path = ''
as $$
declare
  v_attempts int;
begin
  select b.attempts into v_attempts from private.email_batches b where b.id = p_batch;
  if v_attempts >= 5 then
    perform private.email_close(p_batch, 'failed', p_error);
  else
    update private.email_batches b
       set state = 'retry',
           next_try_at = p_now + (array[interval '1 minute', interval '5 minutes', interval '15 minutes',
                                        interval '60 minutes'])[greatest(v_attempts, 1)]
     where b.id = p_batch;
  end if;
end;
$$;

-- Reads Resend's answers to earlier batches (pg_net keeps them in
-- net._http_response), then re-posts at most one batch whose retry is due.
-- Runs even while sending is off, so a test email is collected too.
--   200 (or any other 2xx): the emails named in errors[] fail (refused); the
--   others take the ids in data[] in index order, each counting past the
--   refused ones before it (an email whose account was deleted since has no
--   row, but still has its place), and are sent. Without a data array Resend
--   still took the request: all sent, with error bad_answer.
--   429 quota: Resend sent nothing. The emails are deleted, so their
--   notifications are planned again, and sending pauses for an hour (daily
--   quota) or a day (monthly).
--   401/403: the key was refused. The emails are deleted and sending pauses
--   until the owner switches it on again.
--   409 (the same Idempotency-Key still being worked on), other 429s, 5xx,
--   a time-out, a failed connection, or no answer within 10 minutes: retried.
--   Any other 4xx (422 included): all failed with http_<code>.
-- A body that isn't JSON counts as one without data or name. A batch that
-- can't be read for any other reason is closed (its emails fail with
-- internal) and the others are still read.
-- Once the answers are read, what still waits for an answer or a retry is
-- closed (payload cleared, never posted again) when:
--   it is quiet hours (21:00 to 07:00 in Prague) and it is not a test email:
--   a retry never reaches anyone at night (its emails fail with night);
--   it could not go within 6 hours of the batch being made (stale);
--   someone in it has since deleted their account (account_deleted).
-- A retry carries the same payload under the same Idempotency-Key, so no one
-- can be taken out of it: someone who turned the group off with the stop
-- link, blocked the sender or changed their address after the email was
-- written may still get it, within about 2 hours of the first try (6 with a
-- pause) and never at night.
-- A retry goes out only while nothing is missing (a test email also while
-- sending is off). Returns {collected, posted}.
create or replace function private.email_collect(p_now timestamptz)
returns jsonb
language plpgsql volatile
set search_path = ''
as $$
declare
  v_batch     private.email_batches;
  v_response  record;
  v_body      jsonb;
  v_refused   int[];
  v_collected int := 0;
  v_missing   text[];
  v_retry     uuid;
begin
  for v_batch in
    select b.* from private.email_batches b where b.state = 'waiting' order by b.created_at, b.posted_at
  loop
   begin
    select r.status_code, r.content, r.timed_out, r.error_msg into v_response
      from net._http_response r where r.id = v_batch.net_request_id;
    if not found then
      if p_now - v_batch.posted_at >= interval '10 minutes' then
        perform private.email_retry_later(v_batch.id, p_now, 'no_answer');
        v_collected := v_collected + 1;
      end if;
      continue;
    end if;
    v_collected := v_collected + 1;
    v_body := private.email_json(v_response.content);

    if v_response.status_code is null then
      perform private.email_retry_later(v_batch.id, p_now,
        case when v_response.timed_out or v_response.error_msg ilike '%timeout%' or v_response.error_msg ilike '%timed out%'
             then 'timeout' else 'no_answer' end);
    elsif v_response.status_code between 200 and 299 then
      if jsonb_typeof(v_body -> 'data') = 'array' then
        v_refused := array(select (x ->> 'index')::int
                             from jsonb_array_elements(case when jsonb_typeof(v_body -> 'errors') = 'array'
                                                            then v_body -> 'errors' else '[]'::jsonb end) x
                            where jsonb_typeof(x -> 'index') = 'number');
        update private.emails e
           set state = 'failed', error = 'refused', updated_at = now()
         where e.batch_id = v_batch.id and e.state = 'sending' and e.batch_index = any (v_refused);
        update private.emails e
           set state = 'sent', resend_id = left(v_body -> 'data' -> (o.k::int) ->> 'id', 100),
               sent_at = v_batch.posted_at, updated_at = now()
          from (select x.id, x.batch_index - (select count(*) from unnest(v_refused) r(i)
                                               where r.i < x.batch_index) as k
                  from private.emails x
                 where x.batch_id = v_batch.id and x.state = 'sending') o
         where e.id = o.id;
      else
        update private.emails e
           set state = 'sent', error = 'bad_answer', sent_at = v_batch.posted_at, updated_at = now()
         where e.batch_id = v_batch.id and e.state = 'sending';
      end if;
      perform private.email_close(v_batch.id, 'answered', null);
    elsif v_response.status_code = 429 and v_body ->> 'name' in ('daily_quota_exceeded', 'monthly_quota_exceeded') then
      delete from private.emails e where e.batch_id = v_batch.id and e.state = 'sending';
      update private.email_config c
         set paused_until = greatest(coalesce(c.paused_until, p_now),
                                     p_now + case when v_body ->> 'name' = 'daily_quota_exceeded'
                                                  then interval '1 hour' else interval '24 hours' end)
       where c.id;
      raise notice 'Emails paused: Resend''s % is used up.', replace(v_body ->> 'name', '_exceeded', '');
      perform private.email_close(v_batch.id, 'answered', null);
    elsif v_response.status_code in (401, 403) then
      delete from private.emails e where e.batch_id = v_batch.id and e.state = 'sending';
      update private.email_config c set paused_reason = 'key' where c.id;
      raise notice 'Emails paused: Resend refused the key (HTTP %).', v_response.status_code;
      perform private.email_close(v_batch.id, 'answered', null);
    elsif v_response.status_code between 400 and 499 and v_response.status_code not in (409, 429) then
      perform private.email_close(v_batch.id, 'answered', 'http_' || v_response.status_code);
    else
      perform private.email_retry_later(v_batch.id, p_now, 'http_' || v_response.status_code);
    end if;
   exception when others then
    -- Only the error code: the message could hold an address or content.
    perform private.email_close(v_batch.id, 'failed', 'internal');
    raise notice 'Email batch % not read (%).', v_batch.id, sqlstate;
   end;
  end loop;

  -- Quiet hours: no retry of a notification email goes out at night.
  if extract(hour from p_now at time zone 'Europe/Prague') not between 7 and 20 then
    for v_batch in
      select b.* from private.email_batches b where b.state = 'retry' and not b.is_test
    loop
      perform private.email_close(v_batch.id, 'failed', 'night');
      v_collected := v_collected + 1;
    end loop;
  end if;

  -- A retry that could not go out for 6 hours is given up; Resend keeps an
  -- Idempotency-Key for 24 hours, and the news would be stale by then.
  for v_batch in
    select b.* from private.email_batches b where b.state = 'retry' and b.created_at < p_now - interval '6 hours'
  loop
    perform private.email_close(v_batch.id, 'failed', 'stale');
    v_collected := v_collected + 1;
  end loop;

  -- Someone in a batch that is still unanswered or waiting for a retry has
  -- deleted their account: an answer already in was read above.
  for v_batch in
    select b.* from private.email_batches b
     where b.state in ('waiting', 'retry')
       and exists (select 1 from unnest(b.user_ids) u(id)
                    where not exists (select 1 from public.profiles p where p.id = u.id))
  loop
    perform private.email_close(v_batch.id, 'failed', 'account_deleted');
    v_collected := v_collected + 1;
  end loop;

  -- A retry goes only while nothing is missing (switched off, no key, a
  -- pause); a test email also while sending is off, as it was sent.
  v_missing := private.email_missing(p_now);
  select b.id into v_retry
    from private.email_batches b
   where b.state = 'retry' and b.next_try_at <= p_now
     and (b.is_test or extract(hour from p_now at time zone 'Europe/Prague') between 7 and 20)
     and (cardinality(v_missing) = 0 or (b.is_test and v_missing = array['sending is off']))
   order by b.next_try_at, b.created_at
   limit 1;
  if v_retry is not null then
    perform private.email_post(v_retry, p_now);
  end if;

  return jsonb_build_object('collected', v_collected, 'posted', v_retry is not null);
end;
$$;

-- The minute job (cron gigvanta-email). One run at a time: a second one at
-- the same moment (the job, the owner in the SQL editor, a test email)
-- returns at once. It first reads the answers to earlier batches, and stops
-- there when that re-posted one (one request a minute; missing still says
-- what would stop new emails). Then, unless
-- something is missing (email_missing), it writes the emails due at p_now,
-- most urgent first and only as many as the quota leaves room for (at most
-- 100), each from the data as it is now, and posts them to Resend in one
-- batch. Returns {busy, collected, sent, missing}.
create or replace function private.email_run(p_now timestamptz default now())
returns jsonb
language plpgsql volatile
set search_path = ''
as $$
declare
  v_collect jsonb;
  v_missing text[];
  v_limit   int;
  v_batch   uuid;
  v_payload jsonb := '[]';
  v_users   uuid[] := '{}';
  v_email   uuid;
  v_mail    jsonb;
  d         record;
begin
  if not pg_try_advisory_xact_lock(2026121600) then
    raise notice 'Email run skipped: another run is still going.';
    return jsonb_build_object('busy', true);
  end if;

  v_collect := private.email_collect(p_now);
  if (v_collect ->> 'posted')::boolean then
    return jsonb_build_object('busy', false, 'collected', (v_collect ->> 'collected')::int, 'sent', 0,
                              'missing', to_jsonb(private.email_missing(p_now)));
  end if;

  v_missing := private.email_missing(p_now);
  if cardinality(v_missing) > 0 then
    raise notice 'Emails not sent: %', array_to_string(v_missing, '; ');
    return jsonb_build_object('busy', false, 'collected', (v_collect ->> 'collected')::int, 'sent', 0,
                              'missing', to_jsonb(v_missing));
  end if;

  v_limit := least(100, coalesce(private.email_quota_left(p_now), 100));
  if v_limit > 0 then
    insert into private.email_batches (created_at) values (p_now) returning id into v_batch;
    for d in select * from private.email_due(p_now) limit v_limit loop
      -- One email that can't be written is recorded as failed (so it is not
      -- planned again) and left out; the others still go.
      begin
        v_mail := private.email_compose(
          private.email_address(d.user_id), d.grp,
          (select p.role from public.profiles p where p.id = d.user_id),
          private.email_items_for(d.user_id, d.notification_ids),
          private.may_be_minor(d.user_id), d.user_id);
      exception when others then
        v_mail := null;
        raise notice 'Email for one group not written (%).', sqlstate;
      end;
      insert into private.emails (user_id, grp, item_count, state, error, batch_id, batch_index, created_at,
                                  updated_at)
      values (d.user_id, d.grp, cardinality(d.notification_ids),
              case when v_mail is null then 'failed' else 'sending' end,
              case when v_mail is null then 'compose' end,
              case when v_mail is not null then v_batch end,
              case when v_mail is not null then jsonb_array_length(v_payload) end,
              p_now, now())
      returning id into v_email;
      insert into private.email_items (notification_id, email_id)
      select unnest(d.notification_ids), v_email;
      if v_mail is not null then
        v_payload := v_payload || jsonb_build_array(v_mail);
        v_users := v_users || d.user_id;
      end if;
    end loop;
    if jsonb_array_length(v_payload) = 0 then
      delete from private.email_batches b where b.id = v_batch;
    else
      update private.email_batches b set payload = v_payload, user_ids = v_users where b.id = v_batch;
      perform private.email_post(v_batch, p_now);
    end if;
  end if;

  return jsonb_build_object('busy', false, 'collected', (v_collect ->> 'collected')::int,
                            'sent', jsonb_array_length(v_payload), 'missing', '[]'::jsonb);
end;
$$;

revoke all on function private.email_missing(timestamptz) from public, anon, authenticated;
revoke all on function private.email_post(uuid, timestamptz) from public, anon, authenticated;
revoke all on function private.email_json(text) from public, anon, authenticated;
revoke all on function private.email_close(uuid, text, text) from public, anon, authenticated;
revoke all on function private.email_retry_later(uuid, timestamptz, text) from public, anon, authenticated;
revoke all on function private.email_collect(timestamptz) from public, anon, authenticated;
revoke all on function private.email_run(timestamptz) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 10. The owner's tools (SQL editor) and the jobs
-- -----------------------------------------------------------------------------

-- The switch: select private.email_switch(true) to start sending,
-- select private.email_switch(false) to stop at the next minute (the kill
-- switch; retries stop too). Switching on clears a pause, and the first time
-- also sets sending_since: only notifications made after it are emailed.
create or replace function private.email_switch(p_on boolean)
returns text
language plpgsql volatile
set search_path = ''
as $$
begin
  if p_on then
    update private.email_config c
       set sending = true, sending_since = coalesce(c.sending_since, now()), paused_reason = null,
           paused_until = null
     where c.id;
    return 'Emails are on.';
  end if;
  update private.email_config c set sending = false where c.id;
  return 'Emails are off.';
end;
$$;

-- One sample email of each group to p_to, in one batch, to see how they look:
-- select private.email_send_test('you@example.org'). It works while sending
-- is off and at night, but needs pg_net, the Vault key and room for 3 emails
-- in the quota, and counts toward it. It waits for a minute run under way.
-- The next minute run reads Resend's answer (see email_health). The stop
-- links are signed for the account with that address, if there is one. Its
-- emails are recorded for no account (user_id null): they count toward the
-- quota but never hold back that account's own emails (gaps, six a day).
-- Returns {batch}, or null with a notice saying why nothing was sent.
create or replace function private.email_send_test(p_to text)
returns jsonb
language plpgsql volatile
set search_path = ''
as $$
declare
  v_missing text[];
  v_left    int;
  v_user    uuid;
  v_batch   uuid;
  v_payload jsonb := '[]';
  v_grp     text;
  v_mail    jsonb;
  i         int := 0;
begin
  perform pg_advisory_xact_lock(2026121600);
  v_missing := array(select m from unnest(private.email_missing()) m
                      where m in ('pg_net is missing', 'Vault secret gigvanta_resend_key is missing'));
  if cardinality(v_missing) > 0 then
    raise notice 'Test email not sent: %', array_to_string(v_missing, '; ');
    return null;
  end if;
  v_left := private.email_quota_left(now());
  if v_left < 3 then
    raise notice 'Test email not sent: the quota has room for % emails, it needs room for 3 emails.', v_left;
    return null;
  end if;

  select p.id into v_user
    from auth.users u join public.profiles p on p.id = u.id
   where lower(u.email) = lower(btrim(p_to))
   limit 1;
  insert into private.email_batches (is_test, user_ids)
  values (true, case when v_user is null then '{}'::uuid[] else array[v_user] end)
  returning id into v_batch;

  foreach v_grp in array array['applications', 'messages', 'account'] loop
    v_mail := case v_grp
      when 'applications' then private.email_compose(btrim(p_to), v_grp, 'employer',
        '[{"kind": "application", "title": "New application", "link_id": null, "job": "Venčení psa", "name": null}]',
        false, v_user)
      when 'messages' then private.email_compose(btrim(p_to), v_grp, 'worker',
        '[{"kind": "message", "title": null, "link_id": null, "job": null, "name": null}]', true, v_user)
      else private.email_compose(btrim(p_to), v_grp, 'employer',
        '[{"kind": "verification", "title": "Verification approved", "link_id": null, "job": null, "name": null}]',
        false, v_user)
    end;
    insert into private.emails (user_id, grp, item_count, state, batch_id, batch_index, created_at, updated_at)
    values (null, v_grp, 1, 'sending', v_batch, i, now(), now());
    v_payload := v_payload || jsonb_build_array(v_mail);
    i := i + 1;
  end loop;
  update private.email_batches b set payload = v_payload where b.id = v_batch;
  perform private.email_post(v_batch, now());
  return jsonb_build_object('batch', v_batch);
end;
$$;

-- How sending goes: select private.email_health(). Emails sent in the last
-- 24 hours and 31 days (and Auth's account emails) against the limits and
-- reserves, room left, groups waiting over an hour past their wait (quiet
-- hours, gaps, the daily cap or the quota hold them), emails that failed in
-- the last 24 hours, a pause, what is missing (also when the minute job is
-- missing or switched off), and accounts that get no emails because their
-- address was never proven.
create or replace function private.email_health()
returns jsonb
language plpgsql stable
set search_path = ''
as $$
declare
  v_config  private.email_config;
  v_day     record;
  v_month   record;
  v_missing text[] := private.email_missing();
begin
  select * into v_config from private.email_config c where c.id;
  -- Two statements: plpgsql reads all of one condition before it runs it, so
  -- cron.job may be named only once it is known to exist.
  if to_regclass('cron.job') is null then
    v_missing := v_missing || 'the gigvanta-email job is missing or inactive'::text;
  elsif not exists (select 1 from cron.job j where j.jobname = 'gigvanta-email' and j.active) then
    v_missing := v_missing || 'the gigvanta-email job is missing or inactive'::text;
  end if;
  select * into v_day from private.email_counts(now(), interval '24 hours');
  select * into v_month from private.email_counts(now(), interval '31 days');
  return jsonb_build_object(
    'sent_24h', v_day.sent,
    'sent_31d', v_month.sent,
    'account_24h', v_day.account,
    'account_31d', v_month.account,
    'daily_limit', v_config.daily_limit,
    'monthly_limit', v_config.monthly_limit,
    'daily_reserve', v_config.daily_reserve,
    'monthly_reserve', v_config.monthly_reserve,
    'quota_left', private.email_quota_left(now()),
    'waiting_over_1h', (
      select count(*) from (
        select c.grp, min(c.created_at) as oldest
          from private.email_candidates(now()) c
         group by c.user_id, c.grp) g
       where now() - g.oldest > interval '1 hour'
                                + case g.grp when 'applications' then interval '10 minutes'
                                             when 'messages' then interval '15 minutes'
                                             else interval '5 minutes' end),
    'failed_24h', (select count(*) from private.emails e
                    where e.state = 'failed' and e.updated_at > now() - interval '24 hours'),
    'paused_reason', v_config.paused_reason,
    'paused_until', v_config.paused_until,
    'missing', to_jsonb(v_missing),
    'unproven_accounts', (select count(*) from auth.users u join public.profiles p on p.id = u.id
                           where u.email_confirmed_at is not null
                             and u.confirmation_sent_at is null and u.email_change_sent_at is null));
end;
$$;

-- The daily job (cron gigvanta-email-daily): the record of each email is
-- kept 90 days, a batch (its payload is already cleared once answered) 24
-- hours, and the minute job's run log 7 days. Returns how many of each it
-- deleted. A batch still open after 24 hours (the minute job was stopped
-- that long) is closed first, its emails failed with stale, so none is left
-- sending for good.
create or replace function private.email_housekeeping()
returns jsonb
language plpgsql volatile
set search_path = ''
as $$
declare
  v_emails  int;
  v_batches int;
  v_runs    int := 0;
  v_batch   uuid;
begin
  for v_batch in
    select b.id from private.email_batches b
     where b.state in ('waiting', 'retry') and b.created_at < now() - interval '24 hours'
  loop
    perform private.email_close(v_batch, 'failed', 'stale');
  end loop;
  delete from private.emails e where e.created_at < now() - interval '90 days';
  get diagnostics v_emails = row_count;
  delete from private.email_batches b where b.created_at < now() - interval '24 hours';
  get diagnostics v_batches = row_count;
  if to_regclass('cron.job_run_details') is not null then
    delete from cron.job_run_details d
     using cron.job j
     where j.jobid = d.jobid and j.jobname like 'gigvanta-email%'
       and coalesce(d.end_time, d.start_time) < now() - interval '7 days';
    get diagnostics v_runs = row_count;
  end if;
  return jsonb_build_object('emails', v_emails, 'batches', v_batches, 'runs', v_runs);
end;
$$;

revoke all on function private.email_switch(boolean) from public, anon, authenticated;
revoke all on function private.email_send_test(text) from public, anon, authenticated;
revoke all on function private.email_health() from public, anon, authenticated;
revoke all on function private.email_housekeeping() from public, anon, authenticated;

-- pg_net and the two jobs, where they are available; neither may stop this
-- migration (as in 20261214000600_id_documents_never_reused.sql). Running it
-- again changes nothing: cron.schedule replaces a job of the same name.
-- jobs: begin
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_net') then
    create extension if not exists pg_net with schema extensions;
  else
    raise notice 'pg_net is not available: no notification emails can be sent';
  end if;
exception when others then
  raise notice 'pg_net not enabled: %', sqlerrm;
end $$;

do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron with schema pg_catalog;
    perform cron.schedule('gigvanta-email', '* * * * *', 'select private.email_run()');
    perform cron.schedule('gigvanta-email-daily', '47 3 * * *', 'select private.email_housekeeping()');
  else
    raise notice 'email jobs not scheduled: pg_cron is not available';
  end if;
exception when others then
  raise notice 'email jobs not scheduled: %', sqlerrm;
end $$;
-- jobs: end
