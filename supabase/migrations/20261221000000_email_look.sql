-- The emails' new look: ink bands, a lime rule, tagged items
--
-- The account emails (supabase/templates/*.html) now have an ink header band
-- with the logo, the wordmark and a short label, a lime rule, the card, and
-- an ink footer band with the slogan; each language starts with a small CS or
-- EN chip. The notification and alert emails take the same wrapper and look:
-- each item is a box with a lime bar and a status tag, each search of an
-- alert a box with its job lines. Only the look changes: what each email says,
-- to whom, what it leaves out for someone under 18, its links and its plain
-- text are as before.
--
-- Replaces private.email_texts (as in 20261217000500_search_alerts.sql, with
-- the header labels label.* and the status tags tag.*), private.email_wrapper,
-- private.email_compose and private.email_compose_alerts. Safe to run twice.

-- The wording: as in 20261217000500_search_alerts.sql, with label.<group>
-- (the header band's label: a group, never a name or a title) and tag.<line>
-- (an item's status tag; a removed job's item uses tag.closed).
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
  "footer.noreply": {"cs": "Je to automatická zpráva, neodpovídejte na ni prosím.", "en": "This is an automatic message, so please don't reply to it."},
  "subject.alerts": {"cs": "Nové nabídky k vašim uloženým hledáním", "en": "New jobs for your saved searches"},
  "label.applications": {"cs": "Přihlášky", "en": "Applications"},
  "label.messages": {"cs": "Zprávy", "en": "Messages"},
  "label.account": {"cs": "Účet", "en": "Account"},
  "label.alerts": {"cs": "Uložená hledání", "en": "Saved searches"},
  "tag.application": {"cs": "Přihláška", "en": "Application"},
  "tag.accepted": {"cs": "Přijato", "en": "Accepted"},
  "tag.rejected": {"cs": "Nepřijato", "en": "Not accepted"},
  "tag.cancelled": {"cs": "Zrušeno", "en": "Cancelled"},
  "tag.closed": {"cs": "Uzavřeno", "en": "Closed"},
  "tag.message": {"cs": "Zpráva", "en": "Message"},
  "tag.verification": {"cs": "Ověření", "en": "Verification"},
  "tag.restricted": {"cs": "Omezení", "en": "Restriction"},
  "tag.jobHidden": {"cs": "Pozastaveno", "en": "On hold"},
  "alerts.intro": {"cs": "Na Gigvantě přibyly nabídky, které odpovídají vašim uloženým hledáním.", "en": "There are new jobs on Gigvanta that match your saved searches."},
  "alerts.more": {"cs": "a další ({n})", "en": "and {n} more"},
  "alerts.count": {"cs": "Nové nabídky: {n}", "en": "New jobs: {n}"},
  "alerts.someSearch": {"cs": "Jedno z vašich uložených hledání", "en": "One of your saved searches"},
  "alerts.aJob": {"cs": "Jedna z nabídek", "en": "A job"},
  "alerts.why": {"cs": "Tento e-mail dostáváte, protože jste u uloženého hledání zapnuli e-maily.", "en": "You get this email because you turned on emails for a saved search."}
}$texts$::jsonb;
$fn$;

revoke all on function private.email_texts() from public, anon, authenticated;

-- The account emails' wrapper (supabase/templates/confirmation.html) around
-- the email's own rows: head (with {{title}}, {{preheader}} and {{label}}), then
-- the rows, foot_open, the footer paragraphs, foot_close (the slogan).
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
    .gv-page { background-color: #080908 !important; }
    .gv-card { background-color: #292D27 !important; border-color: #2E332C !important; }
    .gv-text { color: #F2F3EC !important; }
    .gv-muted { color: #ABB1A4 !important; }
    .gv-rule { border-color: #2E332C !important; }
    .gv-accent { color: #C5F653 !important; }
    .gv-box { background-color: #32372F !important; }
    .gv-boxline { border-color: #2E332C !important; }
    .gv-lang { background-color: #32372F !important; color: #F2F3EC !important; }
    .gv-tag2 { background-color: #50564C !important; color: #F2F3EC !important; }
    .gv-tag3 { border-color: #767D70 !important; color: #F2F3EC !important; }
    .gv-btn2 { border-color: #F2F3EC !important; }
    .gv-btn2 a { color: #F2F3EC !important; }
  }
  @media (max-width: 600px) {
    .gv-outer { padding: 0 !important; }
    .gv-hd, .gv-foot { border-radius: 0 !important; }
    .gv-pad { padding-left: 22px !important; padding-right: 22px !important; }
    .gv-h1 { font-size: 27px !important; }
    .gv-label { display: none !important; }
    .gv-full { width: 100% !important; }
    .gv-full a { display: block !important; text-align: center !important; }
    .gv-code { font-size: 30px !important; letter-spacing: 5px !important; }
  }
</style>
</head>
<body class="gv-page" style="margin:0;padding:0;width:100%;background-color:#F5F5EF;-webkit-text-size-adjust:100%;-ms-text-size-adjust:100%;">
<div style="display:none;max-height:0;max-width:0;overflow:hidden;opacity:0;mso-hide:all;font-size:1px;line-height:1px;color:#F5F5EF;">{{preheader}}&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;&nbsp;&zwnj;</div>
<table role="presentation" class="gv-page" width="100%" cellpadding="0" cellspacing="0" border="0" bgcolor="#F5F5EF" style="background-color:#F5F5EF;">
<tr><td class="gv-outer" align="center" style="padding:32px 12px;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;">
<tr><td style="font-size:0;line-height:0;"></td><td width="560" style="width:560px;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;max-width:560px;">
<tr><td class="gv-hd gv-pad" bgcolor="#111310" style="background-color:#111310;border-radius:14px 14px 0 0;padding:22px 36px 20px 36px;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0"><tr>
<td style="vertical-align:middle;"><table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr>
<td style="padding:0 11px 0 0;vertical-align:middle;"><img src="https://gigvanta.eu/img/apple-touch-icon.png" width="34" height="34" alt="Gigvanta" style="display:block;width:34px;height:34px;border:0;border-radius:8px;font-family:Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;font-size:10px;color:#ABB1A4;"></td>
<td style="vertical-align:middle;font-family:'Space Grotesk',Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;font-size:25px;line-height:28px;font-weight:700;letter-spacing:-0.6px;color:#F2F3EC;">gigvanta<span style="color:#C5F653;">.</span></td>
</tr></table></td>
<td class="gv-label" align="right" style="vertical-align:middle;font-family:Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;font-size:11px;line-height:16px;font-weight:600;letter-spacing:1.4px;text-transform:uppercase;color:#ABB1A4;">{{label}}</td>
</tr></table>
</td></tr>
<tr><td bgcolor="#C5F653" style="background-color:#C5F653;height:5px;font-size:1px;line-height:1px;">&nbsp;</td></tr>
<tr><td class="gv-card" bgcolor="#FFFFFF" style="background-color:#FFFFFF;border-left:1px solid #E2E2D9;border-right:1px solid #E2E2D9;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">
$wrap$,
'foot_open', $wrap$</table>
</td></tr>
<tr><td class="gv-foot gv-pad" bgcolor="#111310" style="background-color:#111310;border-radius:0 0 14px 14px;padding:26px 36px 28px 36px;">
$wrap$,
'foot_close', $wrap$<p style="margin:16px 0 0 0;font-family:'Space Grotesk',Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;font-size:14px;line-height:1.4;font-weight:700;letter-spacing:-0.2px;color:#F2F3EC;">Začněte v malém. Dojděte dál.<span style="color:#C5F653;"> / </span><span lang="en" style="white-space:nowrap;">Start small. Go further.</span></p>
</td></tr>
</table>
</td><td style="font-size:0;line-height:0;"></td></tr></table>
</td></tr>
</table>
</body>
</html>
$wrap$);
$fn$;
-- end of generated part

revoke all on function private.email_wrapper() from public, anon, authenticated;

-- One email to p_to about p_items: as in 20261216000100_email_sending.sql
-- (the same subjects, lines, links, safety line, footer and plain text), in
-- the look of the account emails. The header band's label names the group
-- (label.<grp>), never a person or a job. Each item is a box with a lime bar
-- and its status tag (tag.<line>), chosen from the item's kind and fixed title
-- as the line is: lime for news that moves things on (application, accepted,
-- message), grey for news that stops something (rejected, cancelled,
-- restricted, jobHidden), outlined for closed (also a removed job) and
-- verification. The job title and the name, where the line has them, are bold.
create or replace function private.email_compose(p_to text, p_grp text, p_role text, p_items jsonb,
                                                  p_minor boolean, p_user uuid)
returns jsonb
language plpgsql stable
set search_path = ''
as $$
declare
  c_site    constant text := 'https://gigvanta.eu/';
  c_font    constant text := $f$Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif$f$;
  c_heading constant text := $f$'Space Grotesk',Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif$f$;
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
  v_tag     text;
  v_lang    text;
  v_line    text;
  v_html    text := '';
  v_text    text[] := '{}';
  v_foot    text := '';
  v_p       text;
  v_box     text;
  v_muted   text;
  v_foot_p  text;
  v_a       text;
  v_strong  text := '<strong>';
  v_items   text;
  v_gap     text := '<tr><td height="10" style="height:10px;font-size:1px;line-height:1px;">&nbsp;</td></tr>' || chr(10);
  v_tags    jsonb;
  i         int;
begin
  if v_count = 0 or p_grp is null or p_grp not in ('applications', 'messages', 'account') then
    raise exception 'email_compose: no items, or an unknown group';
  end if;

  -- How each status tag looks: lime fill, grey fill, or an outline.
  v_tags := jsonb_build_object(
    'lime', '<span style="display:inline-block;background-color:#C5F653;color:#111310;',
    'grey', '<span class="gv-tag2" style="display:inline-block;background-color:#E2E2D9;color:#111310;',
    'line', '<span class="gv-tag3" style="display:inline-block;border:1px solid #767D70;color:#111310;');

  -- The item lines, chosen per item: without the job when it was left out,
  -- with the name when there is one and the line has a named twin. Each line
  -- is kept as text (for the plain part) and as HTML, with the job and the
  -- name escaped and bold.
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
    v_tag := 'tag.' || case substring(v_base from 6) when 'removed' then 'closed' else substring(v_base from 6) end;
    -- Placeholders become control characters first, so a name or a title
    -- holding "{job}" or "{name}" is never filled in again.
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'cs', replace(replace(replace(replace(v_t -> v_key ->> 'cs', '{job}', chr(1)), '{name}', chr(2)),
                            chr(2), coalesce(v_item ->> 'name', '')), chr(1), coalesce(v_item ->> 'job', '')),
      'en', replace(replace(replace(replace(v_t -> v_key ->> 'en', '{job}', chr(1)), '{name}', chr(2)),
                            chr(2), coalesce(v_item ->> 'name', '')), chr(1), coalesce(v_item ->> 'job', '')),
      'cs_html', replace(replace(private.email_html(replace(replace(v_t -> v_key ->> 'cs', '{job}', chr(1)), '{name}', chr(2))),
                                 chr(2), v_strong || private.email_html(coalesce(v_item ->> 'name', '')) || '</strong>'),
                         chr(1), v_strong || private.email_html(coalesce(v_item ->> 'job', '')) || '</strong>'),
      'en_html', replace(replace(private.email_html(replace(replace(v_t -> v_key ->> 'en', '{job}', chr(1)), '{name}', chr(2))),
                                 chr(2), v_strong || private.email_html(coalesce(v_item ->> 'name', '')) || '</strong>'),
                         chr(1), v_strong || private.email_html(coalesce(v_item ->> 'job', '')) || '</strong>'),
      'tag', v_tag,
      'look', case when v_tag in ('tag.application', 'tag.accepted', 'tag.message') then 'lime'
                   when v_tag in ('tag.closed', 'tag.verification') then 'line'
                   else 'grey' end));
    if not v_t ? v_tag then
      raise exception 'email_compose: no tag %', v_tag;
    end if;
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
  -- The items are rows of one table, which carries the font, with a
  -- 10 px row between two of them.
  v_items := '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="font-family:'
             || c_font || ';">' || chr(10);
  v_box := '<tr><td class="gv-box" bgcolor="#F5F5EF" style="background-color:#F5F5EF;border-left:5px solid #C5F653;'
           || 'border-radius:0 6px 6px 0;padding:13px 16px 14px 14px;">';
  v_p := '<p class="gv-text" style="margin:8px 0 0 0;font-size:15px;line-height:1.5;color:#111310;">';
  v_muted := '<p class="gv-muted" style="margin:0 0 16px 0;font-family:' || c_font
             || ';font-size:14px;line-height:1.55;color:#50564C;">';
  v_foot_p := '<p style="margin:0 0 10px 0;font-family:' || c_font
              || ';font-size:12px;line-height:1.6;color:#ABB1A4;"';
  v_a := '" target="_blank" style="color:#F2F3EC;text-decoration:underline;">';

  foreach v_lang in array array['cs', 'en'] loop
    if v_lang = 'cs' then
      v_html := v_html || '<tr><td class="gv-pad" style="padding:36px 36px 12px 36px;">' || chr(10);
    else
      v_html := v_html
        || '<tr><td class="gv-pad" style="padding:8px 36px 0 36px;"><table role="presentation" width="100%" '
        || 'cellpadding="0" cellspacing="0" border="0">' || chr(10)
        || '<tr><td class="gv-rule" style="border-top:1px solid #E2E2D9;font-size:1px;line-height:1px;height:1px;">'
        || '&nbsp;</td></tr></table>' || chr(10) || '</td></tr>' || chr(10)
        || '<tr><td class="gv-pad" lang="en" style="padding:28px 36px 20px 36px;">' || chr(10);
      v_text := v_text || array['', '---', ''];
    end if;
    v_html := v_html
      || '<table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:0 0 14px 0;"><tr>'
      || '<td class="gv-lang" bgcolor="#111310" style="background-color:#111310;border-radius:3px;padding:3px 7px;'
      || 'font-family:' || c_font || ';font-size:11px;line-height:14px;font-weight:700;letter-spacing:1.2px;color:#C5F653;">'
      || upper(v_lang) || '</td></tr></table>' || chr(10)
      || case when v_lang = 'cs' then '<h1 class="gv-text gv-h1" style="margin:0 0 16px 0;font-family:' || c_heading
                                      || ';font-size:30px;line-height:1.1;'
              else '<h2 class="gv-text" style="margin:0 0 16px 0;font-family:' || c_heading || ';font-size:24px;line-height:1.1;'
         end
      || 'font-weight:700;letter-spacing:-0.8px;color:#111310;">' || private.email_html(v_t -> v_key ->> v_lang)
      || case when v_lang = 'cs' then '</h1>' else '</h2>' end || chr(10);
    v_text := v_text || array[v_t -> v_key ->> v_lang, ''];

    v_html := v_html || v_items;
    for i in 0 .. jsonb_array_length(v_lines) - 1 loop
      v_html := v_html || case when i > 0 then v_gap else '' end || v_box || (v_tags ->> (v_lines -> i ->> 'look'))
        || 'border-radius:3px;padding:2px 7px;font-size:11px;line-height:15px;font-weight:700;'
        || 'letter-spacing:0.9px;text-transform:uppercase;">'
        || private.email_html(v_t -> (v_lines -> i ->> 'tag') ->> v_lang) || '</span>'
        || v_p || (v_lines -> i ->> (v_lang || '_html')) || '</p></td></tr>' || chr(10);
      v_text := v_text || (case when v_count > 1 then '- ' else '' end || (v_lines -> i ->> v_lang));
    end loop;
    v_html := v_html || '</table>' || chr(10);
    if v_count > 10 then
      v_line := replace(v_t -> 'more' ->> v_lang, '{n}', (v_count - 10)::text);
      v_html := v_html || '<p class="gv-muted" style="margin:10px 0 0 0;font-family:' || c_font
                || ';font-size:14px;line-height:1.55;color:#50564C;">' || private.email_html(v_line) || '</p>' || chr(10);
      v_text := v_text || v_line;
    end if;

    v_html := v_html
      || '<table role="presentation" class="gv-full" cellpadding="0" cellspacing="0" border="0" style="margin:16px 0 14px 0;">' || chr(10)
      || case when v_lang = 'cs'
           then '<tr><td class="gv-btn gv-full" bgcolor="#C5F653" style="mso-padding-alt:15px 28px;background-color:#C5F653;'
                || 'border-radius:10px;border-bottom:3px solid #9CC52F;"><a href="' || private.email_html(v_link)
                || '" target="_blank" style="display:inline-block;padding:15px 28px;font-family:' || c_font
                || ';font-size:17px;'
           else '<tr><td class="gv-btn2 gv-full" style="mso-padding-alt:14px 27px;border:2px solid #111310;border-radius:10px;">'
                || '<a href="' || private.email_html(v_link) || '" target="_blank" style="display:inline-block;padding:14px 27px;'
                || 'font-family:' || c_font || ';font-size:16px;'
         end
      || 'font-weight:700;line-height:20px;color:#111310;text-decoration:none;border-radius:10px;">'
      || private.email_html(v_t -> 'button' ->> v_lang) || '&nbsp;&rarr;</a></td></tr></table>' || chr(10)
      || v_muted || private.email_html(v_t -> 'orApp' ->> v_lang) || '</p>' || chr(10);
    v_text := v_text || array['', (v_t -> 'button' ->> v_lang) || ': ' || v_link, v_t -> 'orApp' ->> v_lang];

    if p_minor and p_grp = 'messages' then
      v_html := v_html
        || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin:4px 0 8px 0;">'
        || '<tr><td class="gv-box gv-boxline" bgcolor="#F5F5EF" style="background-color:#F5F5EF;border:1px solid #E2E2D9;'
        || 'border-radius:6px;padding:12px 14px;"><p class="gv-text" style="margin:0;font-family:' || c_font
        || ';font-size:14px;line-height:1.55;color:#111310;">'
        || private.email_html(v_t -> 'safety' ->> v_lang) || '</p></td></tr></table>' || chr(10);
      v_text := v_text || array['', v_t -> 'safety' ->> v_lang];
    end if;
    v_html := v_html || '</td></tr>' || chr(10);

    v_foot := v_foot || v_foot_p || case when v_lang = 'en' then ' lang="en"' else '' end || '>'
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
    'html', replace(replace(replace(v_w ->> 'head', '{{title}}', 'Gigvanta'), '{{preheader}}',
                            private.email_html((v_t -> 'preheader' ->> 'cs') || ' / ' || (v_t -> 'preheader' ->> 'en'))),
                    '{{label}}', private.email_html(v_t -> ('label.' || p_grp) ->> 'cs') || ' &middot; '
                                 || private.email_html(v_t -> ('label.' || p_grp) ->> 'en'))
            || v_html || (v_w ->> 'foot_open') || v_foot || (v_w ->> 'foot_close'),
    'text', array_to_string(v_text, chr(10)),
    'headers', jsonb_build_object('List-Unsubscribe', '<' || v_stop || '>'));
end;
$$;

revoke all on function private.email_compose(text, text, text, jsonb, boolean, uuid) from public, anon, authenticated;

-- One alert email: as in 20261217000500_search_alerts.sql (the same
-- searches, job titles only to an adult, counts to anyone else, links,
-- footer and plain text), in the look of email_compose. Each search is a box
-- with a lime bar: its name in bold, then its job lines (or its count).
create or replace function private.email_compose_alerts(p_to text, p_user uuid, p_adult boolean, p_searches jsonb)
returns jsonb
language plpgsql stable
set search_path = ''
as $$
declare
  c_site    constant text := 'https://gigvanta.eu/';
  c_font    constant text := $f$Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif$f$;
  c_heading constant text := $f$'Space Grotesk',Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif$f$;
  v_t       jsonb := private.email_texts();
  v_w       jsonb := private.email_wrapper();
  v_shown   jsonb;
  v_count   int;
  v_subject text;
  v_link    text;
  v_stop    text;
  v_choose  text := c_site || '#/saved?tab=searches';
  v_privacy text := c_site || '#/privacy';
  v_search  jsonb;
  v_href    text;
  v_name    text;
  v_job     text;
  v_line    text;
  v_more    int;
  v_lang    text;
  v_html    text := '';
  v_text    text[] := '{}';
  v_foot    text := '';
  v_p       text;
  v_box     text;
  v_items   text;
  v_gap     text := '<tr><td height="10" style="height:10px;font-size:1px;line-height:1px;">&nbsp;</td></tr>' || chr(10);
  v_first   boolean;
  v_name_p  text;
  v_item_p  text;
  v_item_a  text;
  v_foot_p  text;
  v_a       text;
begin
  -- The searches the email shows: not one whose jobs all came under an
  -- earlier search.
  v_shown := (select coalesce(jsonb_agg(e.value order by e.o), '[]')
                from jsonb_array_elements(coalesce(p_searches, '[]')) with ordinality e(value, o)
               where coalesce(jsonb_array_length(e.value -> 'shown'), 0) > 0
                  or coalesce((e.value ->> 'more')::int, 0) > 0);
  v_count := jsonb_array_length(v_shown);
  if v_count = 0 then
    raise exception 'email_compose_alerts: no searches';
  end if;
  v_subject := (v_t -> 'subject.alerts' ->> 'cs') || ' / ' || (v_t -> 'subject.alerts' ->> 'en');
  v_link := c_site || case when v_count = 1 then v_shown -> 0 ->> 'link' else '#/saved?tab=searches' end;
  v_stop := c_site || '#/email-off?t='
            || private.email_stop_token(coalesce(p_user, '00000000-0000-0000-0000-000000000000'::uuid))
            || '&g=alerts';

  -- The look of supabase/templates/confirmation.html, as in email_compose.
  v_p := '<p class="gv-text" style="margin:0 0 16px 0;font-family:' || c_font
         || ';font-size:16px;line-height:1.55;color:#111310;">';
  -- The searches are rows of one table, which carries the font, with a
  -- 10 px row between two of them.
  v_items := '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="font-family:'
             || c_font || ';">' || chr(10);
  v_box := '<tr><td class="gv-box" bgcolor="#F5F5EF" style="background-color:#F5F5EF;border-left:5px solid #C5F653;'
           || 'border-radius:0 6px 6px 0;padding:13px 16px 10px 14px;">' || chr(10);
  v_name_p := '<p class="gv-text" style="margin:0 0 6px 0;font-size:15px;line-height:1.4;font-weight:700;color:#111310;">';
  v_item_p := '<p class="gv-text" style="margin:0 0 4px 0;font-size:15px;line-height:1.5;color:#111310;">';
  v_item_a := '" target="_blank" class="gv-text" style="color:#111310;text-decoration:underline;">';
  v_foot_p := '<p style="margin:0 0 10px 0;font-family:' || c_font
              || ';font-size:12px;line-height:1.6;color:#ABB1A4;"';
  v_a := '" target="_blank" style="color:#F2F3EC;text-decoration:underline;">';

  foreach v_lang in array array['cs', 'en'] loop
    if v_lang = 'cs' then
      v_html := v_html || '<tr><td class="gv-pad" style="padding:36px 36px 12px 36px;">' || chr(10);
    else
      v_html := v_html
        || '<tr><td class="gv-pad" style="padding:8px 36px 0 36px;"><table role="presentation" width="100%" '
        || 'cellpadding="0" cellspacing="0" border="0">' || chr(10)
        || '<tr><td class="gv-rule" style="border-top:1px solid #E2E2D9;font-size:1px;line-height:1px;height:1px;">'
        || '&nbsp;</td></tr></table>' || chr(10) || '</td></tr>' || chr(10)
        || '<tr><td class="gv-pad" lang="en" style="padding:28px 36px 20px 36px;">' || chr(10);
      v_text := v_text || array['', '---', ''];
    end if;
    v_html := v_html
      || '<table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:0 0 14px 0;"><tr>'
      || '<td class="gv-lang" bgcolor="#111310" style="background-color:#111310;border-radius:3px;padding:3px 7px;'
      || 'font-family:' || c_font || ';font-size:11px;line-height:14px;font-weight:700;letter-spacing:1.2px;color:#C5F653;">'
      || upper(v_lang) || '</td></tr></table>' || chr(10)
      || case when v_lang = 'cs' then '<h1 class="gv-text gv-h1" style="margin:0 0 14px 0;font-family:' || c_heading
                                      || ';font-size:30px;line-height:1.1;'
              else '<h2 class="gv-text" style="margin:0 0 14px 0;font-family:' || c_heading || ';font-size:24px;line-height:1.1;'
         end
      || 'font-weight:700;letter-spacing:-0.8px;color:#111310;">' || private.email_html(v_t -> 'subject.alerts' ->> v_lang)
      || case when v_lang = 'cs' then '</h1>' else '</h2>' end || chr(10);
    v_text := v_text || array[v_t -> 'subject.alerts' ->> v_lang, '', v_t -> 'alerts.intro' ->> v_lang];
    v_html := v_html || v_p || private.email_html(v_t -> 'alerts.intro' ->> v_lang) || '</p>' || chr(10);

    v_html := v_html || v_items;
    v_first := true;
    for v_search in select e.value from jsonb_array_elements(v_shown) with ordinality e order by e.ordinality loop
      v_more := coalesce((v_search ->> 'more')::int, 0);
      v_href := c_site || (v_search ->> 'link');
      v_name := coalesce(private.email_clean(v_search ->> 'name', 60), v_t -> 'alerts.someSearch' ->> v_lang);
      v_html := v_html || case when v_first then '' else v_gap end
                || v_box || v_name_p || private.email_html(v_name) || '</p>' || chr(10);
      v_first := false;
      v_text := v_text || array['', v_name];
      if p_adult then
        for v_job in
          select coalesce(private.email_clean(j.title, 80), v_t -> 'alerts.aJob' ->> v_lang)
            from jsonb_array_elements_text(v_search -> 'shown') with ordinality s(id, o)
            left join public.jobs j on j.id = s.id::uuid
           order by s.o
        loop
          v_html := v_html || v_item_p || '<a href="' || private.email_html(v_href) || v_item_a
                    || private.email_html(v_job) || '</a></p>' || chr(10);
          v_text := v_text || ('- ' || v_job || ': ' || v_href);
        end loop;
        if v_more > 0 then
          v_line := replace(v_t -> 'alerts.more' ->> v_lang, '{n}', v_more::text);
          v_html := v_html || v_item_p || '<a href="' || private.email_html(v_href) || v_item_a
                    || private.email_html(v_line) || '</a></p>' || chr(10);
          v_text := v_text || ('- ' || v_line || ': ' || v_href);
        end if;
      else
        v_line := replace(v_t -> 'alerts.count' ->> v_lang, '{n}',
                          (coalesce(jsonb_array_length(v_search -> 'shown'), 0)
                           + coalesce((v_search ->> 'more')::int, 0))::text);
        v_html := v_html || v_item_p || '<a href="' || private.email_html(v_href) || v_item_a
                  || private.email_html(v_line) || '</a></p>' || chr(10);
        v_text := v_text || (v_line || ': ' || v_href);
      end if;
      v_html := v_html || '</td></tr>' || chr(10);
    end loop;
    v_html := v_html || '</table>' || chr(10);

    v_html := v_html
      || '<table role="presentation" class="gv-full" cellpadding="0" cellspacing="0" border="0" style="margin:16px 0 14px 0;">' || chr(10)
      || case when v_lang = 'cs'
           then '<tr><td class="gv-btn gv-full" bgcolor="#C5F653" style="mso-padding-alt:15px 28px;background-color:#C5F653;'
                || 'border-radius:10px;border-bottom:3px solid #9CC52F;"><a href="' || private.email_html(v_link)
                || '" target="_blank" style="display:inline-block;padding:15px 28px;font-family:' || c_font
                || ';font-size:17px;'
           else '<tr><td class="gv-btn2 gv-full" style="mso-padding-alt:14px 27px;border:2px solid #111310;border-radius:10px;">'
                || '<a href="' || private.email_html(v_link) || '" target="_blank" style="display:inline-block;padding:14px 27px;'
                || 'font-family:' || c_font || ';font-size:16px;'
         end
      || 'font-weight:700;line-height:20px;color:#111310;text-decoration:none;border-radius:10px;">'
      || private.email_html(v_t -> 'button' ->> v_lang) || '&nbsp;&rarr;</a></td></tr></table>' || chr(10)
      || '</td></tr>' || chr(10);
    v_text := v_text || array['', (v_t -> 'button' ->> v_lang) || ': ' || v_link];

    v_foot := v_foot || v_foot_p || case when v_lang = 'en' then ' lang="en"' else '' end || '>'
      || private.email_html(v_t -> 'alerts.why' ->> v_lang) || ' '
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
      v_t -> 'alerts.why' ->> v_lang,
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
    'html', replace(replace(replace(v_w ->> 'head', '{{title}}', 'Gigvanta'), '{{preheader}}',
                            private.email_html((v_t -> 'alerts.intro' ->> 'cs') || ' / ' || (v_t -> 'alerts.intro' ->> 'en'))),
                    '{{label}}', private.email_html(v_t -> 'label.alerts' ->> 'cs') || ' &middot; '
                                 || private.email_html(v_t -> 'label.alerts' ->> 'en'))
            || v_html || (v_w ->> 'foot_open') || v_foot || (v_w ->> 'foot_close'),
    'text', array_to_string(v_text, chr(10)),
    'headers', jsonb_build_object('List-Unsubscribe', '<' || v_stop || '>'));
end;
$$;

revoke all on function private.email_compose_alerts(text, uuid, boolean, jsonb) from public, anon, authenticated;
