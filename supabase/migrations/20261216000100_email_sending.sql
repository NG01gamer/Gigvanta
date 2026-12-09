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
