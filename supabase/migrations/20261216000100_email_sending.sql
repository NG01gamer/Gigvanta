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
