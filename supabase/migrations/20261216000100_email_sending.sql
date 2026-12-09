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
-- while confirmation was off never proved theirs). Domains that can never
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
     and (u.confirmation_sent_at is not null or u.email_change_sent_at is not null)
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
-- out (the email then uses its line without it). Left out: blank text, and
-- text that could pose as a link or as Gigvanta (an @, ://, www, a
-- letter-dot-letter run such as xyz.cz, or the word gigvanta in any case),
-- checked before and after the clean-up so hidden characters can't split
-- such a run. Invisible formatting characters (zero-width, bidi) are dropped,
-- control characters and line breaks become spaces, spaces are collapsed,
-- and the text is cut to p_max characters (ending in … when longer). A
-- zero-width space after every . and @ stops mail clients making a link.
-- Callers use 60 for names and 80 for job titles.
create or replace function private.email_clean(p_text text, p_max int)
returns text
language sql immutable
set search_path = ''
as $$
  with t as (
    select btrim(regexp_replace(regexp_replace(regexp_replace(p_text,
             '[­؜᠎​-‏‪-‮⁠-⁤⁦-⁯﻿]', '', 'g'),
             '[[:cntrl:]  ]', ' ', 'g'),
             ' {2,}', ' ', 'g')) as s
  )
  select case
    when p_text is null or t.s = '' then null
    when p_text ~* '(@|://|www|[[:alpha:]]\.[[:alpha:]]|gigvanta)'
      or t.s ~* '(@|://|www|[[:alpha:]]\.[[:alpha:]]|gigvanta)' then null
    else regexp_replace(case when char_length(t.s) > p_max then left(t.s, p_max - 1) || '…' else t.s end,
                        '([.@])', '\1' || chr(8203), 'g')
  end
  from t;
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
