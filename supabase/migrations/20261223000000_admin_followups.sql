-- Admins, follow-ups (after 20261222000000_admins.sql)
--
-- 1. The applicants of a job an admin deletes get an email again, as for the
--    employer's own delete: their `job_removed` "Job removed by a moderator"
--    is in the applications group, with its own line ("removed by Gigvanta's
--    moderators"; no job, no name, so the same for someone under 18) and the
--    Closed tag. The employer's "Job removed" is as it was.
-- 2. An admin lifting a limit (admin_set_restricted, false) does what a
--    moderator's Restore of the account in Reports does: every report that
--    counted towards the limit is closed, the people who reported the
--    account are told, and the log gets the restore (`action` `report`)
--    before the admin's `lift`. Before, the reports stayed open and the next
--    one limited the account again.
-- 3. The log says which item an admin acted on, as it was then, in
--    `moderation_log.details`: a job's `title` (an edit: the title as saved,
--    with the `fields` changed), a post's or comment's `excerpt` (its first
--    80 characters, as in the author's notification), an account's `name`
--    (profiles.display_name: "Jana N." for a private profile). Never an
--    email, a year of birth or a message. Rows written before have only
--    `fields` (an edit) or nothing.
-- 4. admin_delete_job refuses a draft (403 draft_job), as admin_update_job
--    does.
-- 5. When an account is deleted, its name leaves the log: the `name` in
--    the details of rows about it is removed, as the names in other
--    people's notifications are (delete_my_account). The rows stay.
--
-- Redefined from their newest bodies: private.email_group
-- (20261216000100_email_sending.sql), private.email_texts and
-- private.email_compose (20261221000000_email_look.sql), and the admin_*
-- functions that write the log (20261222000000_admins.sql). One new helper,
-- private.admin_account, and the trigger of item 5 on public.profiles. No
-- table changes. Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. The email to the applicants of a job a moderator removed
-- -----------------------------------------------------------------------------

-- As in 20261216000100_email_sending.sql; a job a moderator removed
-- ("Job removed by a moderator", jobs_before_delete) is emailed as one its
-- employer removed.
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
    when p_kind = 'job_removed' and p_title in ('Job removed', 'Job removed by a moderator') then 'applications'
    when p_kind = 'message' then 'messages'
    when p_kind = 'verification'
         and p_title in ('Verification approved', 'Verification not approved', 'Verification request expired')
      then 'account'
    when p_kind = 'account_restricted' then 'account'
    when p_kind = 'job_hidden' and p_title = 'Job hidden after reports' then 'account'
  end;
$$;

revoke all on function private.email_group(text, text) from public, anon, authenticated;

-- As in 20261221000000_email_look.sql, with line.removedByModerator: like
-- line.removed it names no job and nobody.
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
  "line.removedByModerator": {"cs": "Nabídku, na kterou jste se přihlásili, odstranila moderace Gigvanty, a tak byla vaše přihláška uzavřena.", "en": "A job you applied for was removed by Gigvanta's moderators, so your application was closed."},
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

-- As in 20261221000000_email_look.sql; a job_removed item titled "Job removed
-- by a moderator" takes line.removedByModerator, and like line.removed the
-- Closed tag and the subject of a closed application.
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
      when 'job_removed' then case v_item ->> 'title'
        when 'Job removed by a moderator' then 'removedByModerator' else 'removed' end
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
    v_tag := 'tag.' || case when substring(v_base from 6) in ('removed', 'removedByModerator') then 'closed'
                            else substring(v_base from 6) end;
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
    if v_key in ('subject.removed', 'subject.removedByModerator') then v_key := 'subject.closed'; end if;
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

-- -----------------------------------------------------------------------------
-- 2. The log names the item
-- -----------------------------------------------------------------------------

-- {"name": <the name everyone sees>} of an account, for the log, or null
-- without a profile. display_name is "Jana N." for a private profile; never
-- an email or a year of birth.
create or replace function private.admin_account(p_user uuid)
returns jsonb
language sql stable
set search_path = ''
as $$
  select jsonb_build_object('name', pr.display_name) from public.profiles pr where pr.id = p_user;
$$;

revoke all on function private.admin_account(uuid) from public, anon, authenticated;

-- As in 20261222000000_admins.sql; the log row's details also hold the
-- title as saved: {"fields": [...], "title": "..."}.
create or replace function public.admin_update_job(p_job uuid, p_patch jsonb, p_reason text default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  -- The fields an employer's own save writes, and only those. Never add
  -- employer_id, hidden or id: jobs_guard (employer_id can't change, hidden
  -- is the moderators') and row_key_fixed (ids never change) only check a
  -- client's write, by current_user, and inside this security-definer
  -- function current_user is the owner, so they let anything through here.
  c_fields constant text[] := array['title', 'description', 'category', 'location', 'payment_type', 'payment',
    'duration', 'duration_kind', 'experience_level', 'remote', 'skills', 'min_age', 'schedule_kind', 'start_date',
    'end_date', 'weekdays', 'start_time', 'end_time', 'status'];
  v_me      uuid := private.admin_caller();
  v_reason  text := private.admin_reason(p_reason);
  v_keys    text[];
  v_changed text[];
  v_old     public.jobs;
  v_new     public.jobs;
begin
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' or p_patch = '{}'::jsonb then
    raise exception 'the changes must be an object of job fields' using errcode = '22023', hint = 'bad_patch';
  end if;
  select array_agg(k order by k) into v_keys from jsonb_object_keys(p_patch) k;
  if not v_keys <@ c_fields then
    raise exception 'only these fields can be changed: %', array_to_string(c_fields, ', ')
      using errcode = '22023', hint = 'bad_patch';
  end if;
  if p_patch ? 'status' and coalesce(p_patch ->> 'status', '') not in ('open', 'closed') then
    raise exception 'the status can only be open or closed' using errcode = '22023', hint = 'bad_patch';
  end if;

  select * into v_old from public.jobs j where j.id = p_job for update;
  if not found then
    raise exception 'there is no such job' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_old.employer_id = v_me then
    raise exception 'admins edit their own jobs in My jobs' using errcode = '42501', hint = 'own_case';
  end if;
  if v_old.status = 'draft' then
    raise exception 'a draft is its employer''s until it is published' using errcode = '42501', hint = 'draft_job';
  end if;

  v_new := jsonb_populate_record(v_old, p_patch);
  select coalesce(array_agg(k order by k), '{}') into v_changed
    from unnest(v_keys) k
   where to_jsonb(v_new) -> k is distinct from to_jsonb(v_old) -> k;
  if cardinality(v_changed) = 0 then
    return to_jsonb(v_old);
  end if;

  execute format('update public.jobs j set %s from jsonb_populate_record(null::public.jobs, $1) r '
                 'where j.id = $2 returning j.*',
                 (select string_agg(format('%I = r.%I', k, k), ', ') from unnest(v_changed) k))
     using p_patch, p_job
      into v_new;

  perform private.notify(v_new.employer_id, 'moderation', 'Job edited by a moderator',
                         format('A Gigvanta moderator edited your job "%s".', v_new.title)
                           || private.admin_reason_text(v_reason),
                         v_new.id);
  perform private.admin_log(v_me, 'job', v_new.id, 'edit', v_reason,
                            jsonb_build_object('fields', to_jsonb(v_changed), 'title', v_new.title));
  return to_jsonb(v_new);
end;
$$;

-- As in 20261222000000_admins.sql; a draft is refused (403 draft_job) as in
-- admin_update_job, and the log row's details hold the title:
-- {"title": "..."}.
create or replace function public.admin_delete_job(p_job uuid, p_reason text default null)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_reason text := private.admin_reason(p_reason);
  v_job    public.jobs;
begin
  select * into v_job from public.jobs j where j.id = p_job for update;
  if not found then
    raise exception 'there is no such job' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_job.employer_id = v_me then
    raise exception 'admins delete their own jobs in My jobs' using errcode = '42501', hint = 'own_case';
  end if;
  if v_job.status = 'draft' then
    raise exception 'a draft is its employer''s until it is published' using errcode = '42501', hint = 'draft_job';
  end if;
  -- Wait for an application step still being saved, and hold the
  -- applications until this is saved, so the check reads them as they are.
  perform private.lock_job_applications(p_job);
  if exists (select 1 from public.applications a where a.job_id = p_job and a.status in ('in_progress', 'completed'))
     or exists (select 1 from public.reviews r where r.job_id = p_job) then
    raise exception 'work on this job is under way or done, so it can''t be deleted; close it instead'
      using errcode = '42501', hint = 'work_under_way';
  end if;

  perform set_config('gigvanta.removed_by_moderator', 'on', true);
  delete from public.jobs j where j.id = p_job;
  perform set_config('gigvanta.removed_by_moderator', '', true);

  perform private.notify(v_job.employer_id, 'moderation', 'Job removed by a moderator',
                         format('A Gigvanta moderator removed your job "%s".', v_job.title)
                           || private.admin_reason_text(v_reason),
                         null);
  perform private.admin_log(v_me, 'job', p_job, 'delete', v_reason, jsonb_build_object('title', v_job.title));
end;
$$;

-- As in 20261222000000_admins.sql; the log row's details hold the start of
-- the post, as the author's notification has it: {"excerpt": "..."}.
create or replace function public.admin_delete_post(p_post uuid, p_reason text default null)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_reason text := private.admin_reason(p_reason);
  v_post   public.posts;
begin
  select * into v_post from public.posts p where p.id = p_post for update;
  if not found or v_post.deleted then
    raise exception 'there is no such post' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_post.author_id = v_me then
    raise exception 'admins delete their own posts on the Community page' using errcode = '42501', hint = 'own_case';
  end if;
  update public.posts p set deleted = true where p.id = p_post;
  perform private.notify(v_post.author_id, 'moderation', 'Post removed by a moderator',
                         format('A Gigvanta moderator removed your post "%s".', private.admin_excerpt(v_post.body))
                           || private.admin_reason_text(v_reason),
                         null);
  perform private.admin_log(v_me, 'post', p_post, 'delete', v_reason,
                            jsonb_build_object('excerpt', private.admin_excerpt(v_post.body)));
end;
$$;

-- As in 20261222000000_admins.sql; the same for a comment.
create or replace function public.admin_delete_comment(p_comment uuid, p_reason text default null)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me      uuid := private.admin_caller();
  v_reason  text := private.admin_reason(p_reason);
  v_comment public.post_comments;
begin
  select * into v_comment from public.post_comments c where c.id = p_comment for update;
  if not found or v_comment.deleted then
    raise exception 'there is no such comment' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_comment.author_id = v_me then
    raise exception 'admins delete their own comments on the Community page' using errcode = '42501', hint = 'own_case';
  end if;
  update public.post_comments c set deleted = true where c.id = p_comment;
  perform private.notify(v_comment.author_id, 'moderation', 'Comment removed by a moderator',
                         format('A Gigvanta moderator removed your comment "%s".', private.admin_excerpt(v_comment.body))
                           || private.admin_reason_text(v_reason),
                         v_comment.post_id);
  perform private.admin_log(v_me, 'comment', p_comment, 'delete', v_reason,
                            jsonb_build_object('excerpt', private.admin_excerpt(v_comment.body)));
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. Lifting a limit closes the reports, as a restore does
-- -----------------------------------------------------------------------------

-- As in 20261222000000_admins.sql, but lifting is a moderator's Restore of
-- the account (public.moderation_resolve 'user' 'restore', as
-- mod_resolve_report calls it): the limit lifted, the reports about the
-- account and its messages closed (open and upheld ones), the reporters of
-- the open ones about the account told ("found no rule broken"), and, when
-- there were reports that counted, a log row as the restore's (`action`
-- `report`, `decision` `restore`) before the admin's `lift`. The account
-- itself is told nothing, as on a restore. Lifting an account that isn't
-- limited changes nothing, its reports included. The admin's own rows
-- (`restrict`, `lift`) hold the account's name in details: {"name": "..."};
-- the restore row has none, as a moderator's restore.
create or replace function public.admin_set_restricted(p_user uuid, p_on boolean, p_reason text default null)
returns boolean
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_reason text := private.admin_reason(p_reason);
  v_counted boolean;
begin
  if p_on is null then
    raise exception 'p_on must be true (limit) or false (lift the limit)' using errcode = '22023';
  end if;
  if p_user = v_me then
    raise exception 'admins can''t limit or lift their own account' using errcode = '42501', hint = 'own_case';
  end if;
  if not exists (select 1 from public.profiles pr where pr.id = p_user) then
    raise exception 'there is no such account' using errcode = 'PT404', hint = 'not_found';
  end if;
  -- One change at a time per account, so nobody is told twice.
  perform pg_advisory_xact_lock(hashtext('gigvanta.restriction'), hashtext(p_user::text));

  if p_on then
    if private.is_restricted(p_user) then
      return true;
    end if;
    insert into private.account_restrictions (user_id, reason) values (p_user, 'moderator')
    on conflict (user_id) do update set reason = excluded.reason, created_at = now(), lifted_at = null, note = null;
    perform private.notify(p_user, 'account_restricted', 'Messaging limited',
                           'A Gigvanta moderator limited your account, so you can''t message anyone under 18 for now.'
                             || private.admin_reason_text(v_reason),
                           null);
    perform private.admin_log(v_me, 'user', p_user, 'restrict', v_reason, private.admin_account(p_user));
    return true;
  end if;

  if not private.is_restricted(p_user) then
    return false;
  end if;
  -- What a moderator's Restore of the account in Reports does
  -- (mod_resolve_report): the limit lifted, every report that counted
  -- towards it closed (so the next one doesn't limit the account again at
  -- once), the reporters told, and the restore in the log.
  v_counted := private.account_reporters(p_user) > 0;
  perform public.moderation_resolve('user', p_user, 'restore', v_reason);
  if v_counted then
    insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision, note)
    values (v_me, 'report', 'user', p_user, 'restore', v_reason);
  end if;
  perform private.admin_log(v_me, 'user', p_user, 'lift', v_reason, private.admin_account(p_user));
  return false;
end;
$$;

-- As in 20261222000000_admins.sql; the log row's details hold the name:
-- {"name": "..."}.
create or replace function public.admin_add_moderator(p_user uuid)
returns text
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me uuid := private.admin_caller();
begin
  if not exists (select 1 from public.profiles pr where pr.id = p_user) then
    raise exception 'there is no such account' using errcode = 'PT404', hint = 'not_found';
  end if;
  if private.is_admin(p_user) then
    return 'admin';
  end if;
  if private.is_minor(p_user) then
    raise exception 'moderators must be 18 or over' using errcode = '42501', hint = 'moderator_minor';
  end if;
  insert into public.moderators (user_id) values (p_user) on conflict (user_id) do nothing;
  if not found then
    return 'already';
  end if;
  perform private.admin_log(v_me, 'user', p_user, 'add_moderator', null, private.admin_account(p_user));
  return 'added';
end;
$$;

-- As in 20261222000000_admins.sql; the same.
create or replace function public.admin_remove_moderator(p_user uuid)
returns text
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me uuid := private.admin_caller();
begin
  if private.is_admin(p_user) then
    raise exception 'admins are removed by the owner in the database' using errcode = '42501', hint = 'is_admin';
  end if;
  delete from public.moderators m where m.user_id = p_user;
  if not found then
    return 'not_moderator';
  end if;
  perform private.admin_log(v_me, 'user', p_user, 'remove_moderator', null, private.admin_account(p_user));
  return 'removed';
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. A deleted account's name leaves the log
-- -----------------------------------------------------------------------------

-- The profile goes with the account (on delete cascade from auth.users), so
-- this runs for a deletion from the app and from the dashboard alike.
create or replace function private.log_forget_name()
returns trigger
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  update public.moderation_log ml
     set details = ml.details - 'name'
   where ml.target_kind = 'user' and ml.target_id = old.id
     and ml.details ? 'name';
  return old;
end;
$$;

revoke all on function private.log_forget_name() from public, anon, authenticated;

drop trigger if exists profiles_log_forget_name on public.profiles;
create trigger profiles_log_forget_name after delete on public.profiles
  for each row execute function private.log_forget_name();

-- -----------------------------------------------------------------------------
-- 6. Grants, as in 20261222000000_admins.sql
-- -----------------------------------------------------------------------------

revoke all on function public.admin_update_job(uuid, jsonb, text), public.admin_delete_job(uuid, text),
  public.admin_delete_post(uuid, text), public.admin_delete_comment(uuid, text),
  public.admin_set_restricted(uuid, boolean, text), public.admin_add_moderator(uuid),
  public.admin_remove_moderator(uuid) from public, anon, authenticated;
grant execute on function public.admin_update_job(uuid, jsonb, text), public.admin_delete_job(uuid, text),
  public.admin_delete_post(uuid, text), public.admin_delete_comment(uuid, text),
  public.admin_set_restricted(uuid, boolean, text), public.admin_add_moderator(uuid),
  public.admin_remove_moderator(uuid) to authenticated;

notify pgrst, 'reload schema';
