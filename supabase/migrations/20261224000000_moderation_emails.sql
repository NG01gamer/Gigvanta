-- A moderator's notices are emailed (after 20261223000000_admin_followups.sql)
--
-- The four notices of kind `moderation` that an admin's action writes
-- (admin_update_job, admin_delete_job, admin_delete_post,
-- admin_delete_comment) stayed in the app, so an employer whose job a
-- moderator removed found out only there. Now they are emailed in the
-- account group, with the employer's "Job hidden after reports" and a limit
-- on the account: the "Your account" choice in Settings and its stop link
-- (`g=account`) govern them, and the account group's wait (5 minutes), gap
-- (an hour), quiet hours (none from 21:00 to 07:00 Prague time) and six a
-- day hold.
--
-- Each has its own line, in Czech and English, and the Moderation tag:
--   "Job edited by a moderator" (employer): "A Gigvanta moderator edited
--     your job “<title>”.", the job's title as it is now, made safe, as
--     "Job hidden after reports" names it; "… one of your jobs." when the
--     job is gone or its title is left out. Links to the job in My jobs.
--   "Job removed by a moderator" (employer): "… removed one of your jobs."
--     The job is gone, so no title, as in its applicants' email. My jobs.
--   "Post removed by a moderator" (author): "… removed one of your posts."
--     The Community.
--   "Comment removed by a moderator" (author): "… removed one of your
--     comments." The post it was on while the author can still see it,
--     otherwise the Community.
-- Never the post's or comment's text, the admin's reason (as the email of a
-- limit has none) or anyone's name, so the email is the same for someone
-- under 18.
--
-- Redefined from their newest bodies: private.email_group, private.email_texts
-- and private.email_compose (20261223000000_admin_followups.sql),
-- private.email_link and private.email_items_for
-- (20261216000100_email_sending.sql). No table changes. Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Which notices are emailed, and where each email links
-- -----------------------------------------------------------------------------

-- As in 20261223000000_admin_followups.sql; the four `moderation` notices an
-- admin's action writes to the employer or the author are in the account
-- group, with "Job hidden after reports" and a limit on the account.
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
    when p_kind = 'moderation'
         and p_title in ('Job edited by a moderator', 'Job removed by a moderator', 'Post removed by a moderator',
                         'Comment removed by a moderator')
      then 'account'
  end;
$$;

revoke all on function private.email_group(text, text) from public, anon, authenticated;

-- As in 20261216000100_email_sending.sql, with a moderator's notices, as the
-- website's hrefFor links them: the job edited in My jobs, My jobs for a job
-- removed, the Community for a post removed, and the post a comment was
-- removed from (link_id), or the Community when there is none.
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
    when p_kind = 'moderation' and p_title = 'Job edited by a moderator'
      then '#/my-jobs' || coalesce('/' || p_link_id, '')
    when p_kind = 'moderation' and p_title = 'Job removed by a moderator' then '#/my-jobs'
    when p_kind = 'moderation' and p_title = 'Post removed by a moderator' then '#/community'
    when p_kind = 'moderation' and p_title = 'Comment removed by a moderator'
      then '#/community' || coalesce('/' || p_link_id, '')
    else '#/notifications'
  end;
$$;

revoke all on function private.email_link(text, text, uuid) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. The items: an edited job's title; a comment's post only while it is seen
-- -----------------------------------------------------------------------------

-- As in 20261216000100_email_sending.sql, with two changes for a moderator's
-- notices. "Job edited by a moderator" carries the job's title as it is now,
-- as "Job hidden after reports" does (none once the job is gone; "Job removed
-- by a moderator" has none, its job is gone). "Comment removed by a
-- moderator" keeps its link_id (the post) only while the person can still see
-- the post as the Community shows it (not deleted; not hidden after reports
-- and no block either way, unless it is their own post); otherwise link_id is
-- null and the email links to the Community. The notices' bodies, which hold
-- the post's or comment's start, the job's title and the admin's reason, are
-- never read here.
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
           'link_id', case when n.kind = 'moderation' and n.title = 'Comment removed by a moderator'
                            and not exists (select 1 from public.posts po
                                             where po.id = n.link_id and not po.deleted
                                               and (po.author_id = p_user
                                                    or (not po.hidden and not public.is_blocked(p_user, po.author_id))))
                           then null else n.link_id end,
           'job', case when n.kind in ('application', 'application_status', 'job_hidden')
                         or (n.kind = 'moderation' and n.title = 'Job edited by a moderator')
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
-- 3. The wording and the lines
-- -----------------------------------------------------------------------------

-- As in 20261223000000_admin_followups.sql, with a moderator's notices: a
-- subject and a line each, and one new tag, tag.moderation, as no tag said
-- what happened (Closed and Restriction say something else of a job, a post
-- or a comment). Only the edited job's line names the job, with a .nojob
-- twin as line.jobHidden has; none names a post, a comment, a reason or a
-- person, so every line is the same for someone under 18.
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
  "subject.jobEditedByModerator": {"cs": "Moderace Gigvanty upravila vaši nabídku", "en": "A Gigvanta moderator edited your job"},
  "subject.jobRemovedByModerator": {"cs": "Moderace Gigvanty odstranila vaši nabídku", "en": "A Gigvanta moderator removed your job"},
  "subject.postRemovedByModerator": {"cs": "Moderace Gigvanty odstranila váš příspěvek", "en": "A Gigvanta moderator removed your post"},
  "subject.commentRemovedByModerator": {"cs": "Moderace Gigvanty odstranila váš komentář", "en": "A Gigvanta moderator removed your comment"},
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
  "line.jobEditedByModerator": {"cs": "Moderace Gigvanty upravila vaši nabídku „{job}“.", "en": "A Gigvanta moderator edited your job “{job}”."},
  "line.jobEditedByModerator.nojob": {"cs": "Moderace Gigvanty upravila jednu z vašich nabídek.", "en": "A Gigvanta moderator edited one of your jobs."},
  "line.jobRemovedByModerator": {"cs": "Moderace Gigvanty odstranila jednu z vašich nabídek.", "en": "A Gigvanta moderator removed one of your jobs."},
  "line.postRemovedByModerator": {"cs": "Moderace Gigvanty odstranila jeden z vašich příspěvků.", "en": "A Gigvanta moderator removed one of your posts."},
  "line.commentRemovedByModerator": {"cs": "Moderace Gigvanty odstranila jeden z vašich komentářů.", "en": "A Gigvanta moderator removed one of your comments."},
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
  "tag.moderation": {"cs": "Moderace", "en": "Moderation"},
  "alerts.intro": {"cs": "Na Gigvantě přibyly nabídky, které odpovídají vašim uloženým hledáním.", "en": "There are new jobs on Gigvanta that match your saved searches."},
  "alerts.more": {"cs": "a další ({n})", "en": "and {n} more"},
  "alerts.count": {"cs": "Nové nabídky: {n}", "en": "New jobs: {n}"},
  "alerts.someSearch": {"cs": "Jedno z vašich uložených hledání", "en": "One of your saved searches"},
  "alerts.aJob": {"cs": "Jedna z nabídek", "en": "A job"},
  "alerts.why": {"cs": "Tento e-mail dostáváte, protože jste u uloženého hledání zapnuli e-maily.", "en": "You get this email because you turned on emails for a saved search."}
}$texts$::jsonb;
$fn$;

revoke all on function private.email_texts() from public, anon, authenticated;

-- As in 20261223000000_admin_followups.sql; a `moderation` item takes its own
-- line by its title, and tag.moderation: an outline as Closed for the edit,
-- grey as Restriction for a removal. An email with one of them alone has the
-- line's own subject (subject.<line>), as the account lines have; with more,
-- the account group's.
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
      when 'moderation' then case v_item ->> 'title'
        when 'Job edited by a moderator' then 'jobEditedByModerator'
        when 'Job removed by a moderator' then 'jobRemovedByModerator'
        when 'Post removed by a moderator' then 'postRemovedByModerator'
        when 'Comment removed by a moderator' then 'commentRemovedByModerator' end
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
                            when v_item ->> 'kind' = 'moderation' then 'moderation'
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
                   when v_tag in ('tag.closed', 'tag.verification') or v_base = 'line.jobEditedByModerator' then 'line'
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

notify pgrst, 'reload schema';
