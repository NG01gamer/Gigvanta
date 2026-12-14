-- A deleted job keeps its chats; a limited account under 18 is limited too;
-- job edits, the employer's other notices, reviews, comments, emails and new
-- names are no free channel to people a limited account may not write to.
--
--   1. Deleting a job (the employer's DELETE on jobs, or
--      public.admin_delete_job) deleted every chat about it, with all its
--      messages, whenever the two people also had a general chat
--      (conversations.job_id was ON DELETE CASCADE, and
--      private.jobs_before_delete detached a job's chat only when there was
--      no general one to collide with). A reported message went with it, its
--      report lost its text and its account, and it stopped counting toward
--      the three reporters that stop an account messaging anyone under 18. A
--      chat could also be tied to anyone's job (job_id was never checked), so
--      a stranger's deletion wiped it. Now:
--      * No chat or message is ever lost to a job deletion. A job's chat
--        between two people who have no general chat becomes their general
--        chat, as before. One between two people who already have a general
--        chat stays as it is, with job_id null and the new
--        conversations.former_job_id holding the deleted job's id (no foreign
--        key: the job is gone). Each pair has one general chat
--        (former_job_id null) and one chat per job, as before: the unique
--        constraint conversations_pair_job_key becomes a unique index of the
--        same name over the chats whose former_job_id is null. Kept chats
--        have no uniqueness of their own: a deleted job's id could come
--        back (from the server now: a client can't reuse one, item 9), and
--        its second deletion must not collide with the chat kept from the
--        first (a first version of this
--        file had a unique index conversations_pair_former_job_key that made
--        such a job undeletable; it is dropped). The foreign key is ON DELETE
--        SET NULL, so even a deletion that skips the trigger (none does
--        today) keeps the chats.
--      * A new chat's job_id must be a job of one of the two (its employer is
--        user_a or user_b): otherwise 403 (42501). former_job_id is the
--        server's: a client sets it on no insert and changes it on no update
--        (403). private.conversations_safety and public.contact_check treat a
--        kept chat as a chat between the two, never as their general one.
--   2. private.contact_refusal answered null for any sender who counts as
--      under 18 (private.is_minor_sender) before it looked at the sender's
--      limit, and private.conversations_safety and public.contact_check
--      returned early for those senders, so an account limited after reports
--      or by an admin kept messaging people under 18 whenever its birth year
--      said under 18 (self-declared at sign-up). Now the limit comes first:
--      a limited account gets 'restricted' toward anyone under 18 in new and
--      existing chats and from contact_check, whatever its own age. Young
--      people who aren't limited still write to anyone, with no other rule.
--      A limited young account is treated as an adult's would be by
--      conversations_safety and contact_check: both limits are checked
--      before the answer and each answer about someone new counts
--      (contact_check), so the answer can't sort profiles into under and
--      over 18 without limit.
--   3. private.jobs_after_update told every applicant (people under 18 too)
--      of each pay change and each close, with the job's title, the
--      employer's own text, and nothing limited it: a limited employer had a
--      free channel to applicants under 18 and anyone could get past the
--      message rate limits by editing a job. Now (private.job_notice):
--      * An applicant under 18 whose employer's account is limited
--        (private.contact_refusal says 'restricted': after reports, by an
--        admin or by a moderator's uphold) gets the notice without the
--        title: "The pay for a job you applied to has changed." (no amount
--        either: jobs.payment takes any 10-digit number, a phone number for
--        one; the employer itself can't change the pay of such a job, item
--        9, so this is a moderator's change), "A job you applied to is no longer taking applications. ...",
--        "A job you applied to is now only open to people aged <n> or over,
--        ...", "A job you applied to was removed by the employer, ..." (or
--        "by a Gigvanta moderator"), "A job you applied to was reported and
--        is hidden. ..." (private.tell_job_hidden). The link to the job stays.
--      * "Pay changed" and the employer's "Job closed" come at most one
--        unread a day per job and applicant: while the last one, from the
--        last day, is still unread, it is brought up to date in place (its
--        text) instead of a new one. Once it was read, the next change is a
--        new notice. A pay cut (or a change of pay type) is always a new
--        notice at the top, even while the last one is unread (it may have
--        been seen in the list), up to three "Pay changed" a day per job and
--        applicant; past that it too is brought up to date in place. The
--        nightly close of a job past its last day is told as before.
--   4. The employer's other notices to an applicant carried the job's title
--      too (private.applications_after: accepted, rejected, started,
--      completed, place or work cancelled; private.applications_shortlist_notice),
--      and a review's notice the reviewer's name and the title
--      (private.reviews_after_insert). Where the sender is limited toward the
--      recipient (private.contact_refusal says 'restricted'), they go
--      without them: "A job
--      you applied to: accepted" (rejected, in progress, completed,
--      shortlisted), "The employer cancelled your place on a job you applied
--      to.", "The employer cancelled the work on a job you applied to.", "You
--      were rated <n>/5 for a job." A review's comment is refused there (403
--      hint comment_refused, as a cancel reason is: reason_refused), but only
--      for a review that would otherwise be saved (the reviewer's own, about
--      a completed job of the two, neither blocking the other): any other is
--      refused by row-level security as before, whoever it is about, so the
--      refusal tells nobody whether someone is under 18.
--   5. A comment reached a post's author as a notice, with its text, from
--      anyone: a limited account wrote to people under 18 that way. A
--      limited account's comment on the post of someone under 18, or an edit
--      of the text of one, is refused (403 hint restricted;
--      private.post_comments_safety). A new comment is refused so only on a
--      post the account may comment on (private.post_visible); any other is
--      refused by row-level security as before. Signed-out visitors don't
--      see posts by people under 18 (20261224100000_minor_privacy.sql), so
--      the refusal tells nobody anything new.
--   6. Emails read the job's title when they are sent (private.email_items_for):
--      an email to someone under 18 whose job's employer is limited names no
--      job (the line's .nojob twin), so a limited employer's title doesn't
--      reach an inbox either.
--      (Only 'restricted' leaves the title or a review's comment out, items
--      3, 4, 6 and 10; a cancel reason is refused for any refusal, as in
--      20261224200000_review_safety.sql. A first version of this file did so for any refusal,
--      so an employer from before birth years were asked
--      ('adult_unconfirmed') or one whose year was corrected
--      ('minor_reply_needed') lost their titles too, though nothing limits
--      their job's text, which the applicant reads live anyway, and a
--      review's comment.)
--   7. A limited account can't change its name (403 hint name_locked;
--      private.private_details_name_lock): its name is shown live in the
--      chat list and chats of people under 18 it wrote to before, so a new
--      one would be a message to them. Once the limit is lifted, it can. A
--      name changed by others (an operator's clean-up with the service key)
--      or shortened (private_profile) reaches every notice as before
--      (private.profiles_rename_notifications; a first version of this file
--      kept the old name in the notices of people under 18, so a clean-up
--      or a switch to a private profile never reached them).
--   8. A reported job deleted by its owner before a moderator saw it left the
--      moderators' queue without its account (private.report_target_owner
--      read the job, a hidden job's copy and retained rows only). The account
--      a report's copy recorded (private.report_snapshots.owner_id) is now
--      the last fallback.
--   9. A limited employer still reached an applicant under 18 through the
--      job's own text: the title, description, skills and duration, shown
--      live in My applications, on the job's page (a closed job only its
--      applicants can read, so a private board), and beside the chat about
--      it, with title-less notices to ping them; and through its numbers:
--      the pay (777123456 shows as "777 123 456 Kč/h", a phone number, with
--      a "Pay changed" ping each time), the dates and times, and its other
--      choices. Now a limited employer can't change any of these (403 hint
--      job_text_locked; private.jobs_text_lock) on a job someone under 18
--      applied to (any status) or chats about. Closing, opening, raising
--      the minimum age and deleting stay allowed; a moderator's edit
--      (public.admin_update_job) too; once the limit is lifted, it can.
--      And no account, limited or not, can give a new job the id of a
--      deleted one (409 "this id is already in use"; the ids are kept in
--      private.deleted_job_ids, filled by private.jobs_deleted_id and
--      checked by private.jobs_deleted_id_check after the insert, so a
--      deletion racing an upsert can't slip past): old notices, kept chats
--      and emails link to it, and a second account's job under it put its
--      title into a minor's email about the deleted job. A first version
--      of this file refused that only to the limited employer itself, and
--      before the insert, where an upsert sent while the job was being
--      deleted got through.
--  10. A notice of a later birth year closing an application
--      (private.private_details_age_rules) named the job of a limited
--      employer: now title-less there too.
--
-- Redefined from their newest bodies: private.contact_refusal
-- (20261224100000_minor_privacy.sql), private.conversations_safety
-- (20261212000200_report_evidence_and_limits.sql), public.contact_check
-- (20261213000100_own_reports_closed_and_job_chat_checks.sql),
-- private.conversations_guard (20261202000000_microwork.sql),
-- private.jobs_before_delete (20261222000000_admins.sql),
-- private.jobs_after_update (20261217000100_ended_jobs.sql),
-- private.applications_after (20261224200000_review_safety.sql),
-- private.applications_shortlist_notice (20261217000200_shortlist_and_confirm.sql),
-- private.reviews_after_insert (20261210000001_notification_actor.sql),
-- private.profiles_rename_notifications (20261211010000_notification_names.sql),
-- private.email_items_for (20261224000000_moderation_emails.sql),
-- private.tell_job_hidden (20261211001000_youth_safety_fixes.sql),
-- private.report_target_owner (20261224200000_review_safety.sql) and
-- private.private_details_age_rules (20261220000000_age_rechecks.sql). New:
-- private.job_notice, private.job_read_by_minors,
-- private.conversations_job_check, private.post_comments_safety,
-- private.reviews_comment_check, private.private_details_name_lock,
-- private.jobs_text_lock, private.jobs_deleted_id and
-- private.jobs_deleted_id_check (triggers), and the table
-- private.deleted_job_ids.
-- The column is added at the end of conversations. Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Chats outlive their job
-- -----------------------------------------------------------------------------

alter table public.conversations add column if not exists former_job_id uuid;

do $$
begin
  if exists (select 1 from pg_constraint
              where conname = 'conversations_pair_job_key' and conrelid = 'public.conversations'::regclass) then
    alter table public.conversations drop constraint conversations_pair_job_key;
  end if;
end $$;

-- One general chat per pair and one per job (a null job counts as one value),
-- among the chats whose job wasn't deleted ...
create unique index if not exists conversations_pair_job_key
  on public.conversations (user_a, user_b, job_id) nulls not distinct
  where former_job_id is null;
-- Kept chats are not unique per pair and deleted job: a job's id can be
-- used again after its deletion (clients may choose ids), and deleting it
-- again must keep that chat too.
drop index if exists public.conversations_pair_former_job_key;

do $$
begin
  if exists (select 1 from pg_constraint
              where conname = 'conversations_job_id_fkey' and conrelid = 'public.conversations'::regclass
                and confdeltype <> 'n') then
    alter table public.conversations drop constraint conversations_job_id_fkey;
  end if;
  if not exists (select 1 from pg_constraint
                  where conname = 'conversations_job_id_fkey' and conrelid = 'public.conversations'::regclass) then
    alter table public.conversations
      add constraint conversations_job_id_fkey foreign key (job_id) references public.jobs (id) on delete set null;
  end if;
end $$;

-- As in 20261222000000_admins.sql, with two changes. A job's chat between two
-- people who already have a general chat is kept (former_job_id = the job)
-- instead of going with the job. And an applicant the employer is limited
-- toward hears of the deletion without the job's title (private.job_notice).
create or replace function private.jobs_before_delete()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_mod boolean := coalesce(current_setting('gigvanta.removed_by_moderator', true), '') = 'on';
begin
  perform private.job_notice(a.worker_id, old.employer_id, null, 'job_removed',
                             case when v_mod then 'Job removed by a moderator' else 'Job removed' end,
                             format(case when v_mod
                                         then '"%s" was removed by a Gigvanta moderator, so your application was closed.'
                                         else '"%s" was removed by the employer, so your application was closed.' end,
                                    old.title),
                             case when v_mod
                                  then 'A job you applied to was removed by a Gigvanta moderator, so your application was closed.'
                                  else 'A job you applied to was removed by the employer, so your application was closed.' end,
                             false)
     from public.applications a
    where a.job_id = old.id and a.status in ('pending', 'accepted');

  -- (The subquery reads the chats as they were before this update.)
  update public.conversations c
     set job_id = null,
         former_job_id = case when exists (select 1 from public.conversations o
                                            where o.user_a = c.user_a and o.user_b = c.user_b
                                              and o.job_id is null and o.former_job_id is null)
                              then old.id end
   where c.job_id = old.id;
  return old;
end;
$$;

revoke all on function private.jobs_before_delete() from public, anon, authenticated;

-- A new chat is about a job of one of the two, and only the server keeps a
-- deleted job's id. Runs before conversations_safety (triggers fire in name
-- order), so a refused chat isn't counted against the rate limit.
create or replace function private.conversations_job_check()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  -- (A security definer function runs as its owner: the request's role is
  -- the setting.)
  if new.former_job_id is not null and coalesce(current_setting('role', true), '') in ('anon', 'authenticated') then
    raise exception 'a chat can''t be marked as about a deleted job' using errcode = '42501';
  end if;
  if new.job_id is not null
     and not exists (select 1 from public.jobs j
                      where j.id = new.job_id and j.employer_id in (new.user_a, new.user_b)) then
    raise exception 'a chat can only be about a job of one of the two' using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke all on function private.conversations_job_check() from public, anon, authenticated;

drop trigger if exists conversations_job_check on public.conversations;
create trigger conversations_job_check before insert on public.conversations
  for each row execute function private.conversations_job_check();

-- As in 20261202000000_microwork.sql; former_job_id can't change either, and
-- a client's change to last_message_at is ignored.
create or replace function private.conversations_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') and tg_op = 'UPDATE' then
    if new.user_a is distinct from old.user_a or new.user_b is distinct from old.user_b
       or new.job_id is distinct from old.job_id or new.former_job_id is distinct from old.former_job_id then
      raise exception 'conversation participants/job cannot change' using errcode = '42501';
    end if;
    -- Only a new message moves a chat up (private.messages_after_insert, a
    -- server trigger): a client's own time is kept out, so nobody can pin a
    -- chat at the top of the other person's list, or bump it, without writing.
    new.last_message_at := old.last_message_at;
  end if;
  return new;
end;
$$;

revoke all on function private.conversations_guard() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. A limited account is limited whatever its age
-- -----------------------------------------------------------------------------

-- As in 20261224100000_minor_privacy.sql; the limit is checked before the
-- sender's own age, so it holds for an account that counts as under 18 too.
create or replace function private.contact_refusal(p_sender uuid, p_other uuid, p_new_conversation boolean)
returns text
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
begin
  if not private.is_minor(p_other) then
    return null;
  end if;
  if private.is_restricted(p_sender) then
    return 'restricted';
  end if;
  if private.is_minor_sender(p_sender) then
    return null;
  end if;
  if private.needs_reply_again(p_sender, p_other) then
    return 'minor_reply_needed';
  end if;
  if p_new_conversation
     and not exists (select 1 from public.applications a join public.jobs j on j.id = a.job_id
                      where a.worker_id = p_other and j.employer_id = p_sender and a.status <> 'withdrawn')
     and not exists (select 1 from public.messages m join public.conversations c on c.id = m.conversation_id
                      where m.sender_id = p_other
                        and c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other)) then
    return 'minor_contact';
  end if;
  if private.employer_unconfirmed(p_sender)
     and not exists (select 1 from public.conversations c
                      where c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other)) then
    return 'adult_unconfirmed';
  end if;
  return null;
end;
$$;

revoke all on function private.contact_refusal(uuid, uuid, boolean) from public, anon, authenticated;

-- As in 20261212000200_report_evidence_and_limits.sql, with two changes. A
-- young sender whose account is limited goes the way an adult does: both
-- limits first, then contact_refusal ('restricted' toward someone under 18),
-- so over a limit every new chat gets the same 429 whoever it is with. And a
-- chat kept from a deleted job is not the general chat a new one would
-- collide with.
create or replace function private.conversations_safety()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_me    uuid := auth.uid();
  v_other uuid;
  v_why   text;
begin
  new.minor_adult := private.minor_adult(new.user_a, new.user_b);
  if tg_op = 'UPDATE' then return new; end if;
  if not private.from_client() or v_me is null or v_me not in (new.user_a, new.user_b) then
    return new;   -- RLS decides
  end if;
  -- Already there (sent again, or the other person opened it first): the
  -- conflict answers, as before.
  if exists (select 1 from public.conversations c
              where c.id = new.id
                 or (c.user_a = new.user_a and c.user_b = new.user_b and c.job_id is not distinct from new.job_id
                     and c.former_job_id is null)) then
    return new;
  end if;
  v_other := case when v_me = new.user_a then new.user_b else new.user_a end;
  -- A young person may start a chat with anyone, unless their account is
  -- limited (then as below).
  if private.is_minor_sender(v_me) and not private.is_restricted(v_me) then
    perform private.rate_limit('conversation');
    return new;
  end if;
  -- Both limits before the answer, so that over either one every new chat
  -- gets the same 429, whoever it is with.
  perform private.rate_limit_check('contact_check');
  perform private.rate_limit_check('conversation');
  v_why := private.contact_refusal(v_me, v_other, true);
  if v_why is not null then
    perform private.rate_limit('contact_check');
    perform private.refuse_contact_quietly(v_why);
    return null;
  end if;
  perform private.rate_limit('conversation');
  return new;
end;
$$;

revoke all on function private.conversations_safety() from public, anon, authenticated;

-- As in 20261213000100_own_reports_closed_and_job_chat_checks.sql, with two
-- changes. Only a young caller whose account isn't limited always hears null,
-- uncounted; a limited one goes the way an adult does (and hears 'restricted'
-- toward someone under 18), so each answer about someone new counts and the
-- limit holds. And a chat kept from a deleted job is not their general chat.
create or replace function public.contact_check(p_other uuid)
returns jsonb
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  if private.is_minor_sender(v_me) and not private.is_restricted(v_me) then
    return jsonb_build_object('refusal', null);
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other)
                and c.job_id is null and c.former_job_id is null) then
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other)) then
    perform private.rate_limit_check('contact_check');
    perform private.rate_limit_check('conversation');
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  perform private.rate_limit('contact_check');
  return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, true));
end;
$$;

revoke all on function public.contact_check(uuid) from public, anon;
grant execute on function public.contact_check(uuid) to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 3. Job notices: no employer's text where they may not write, at most daily
-- -----------------------------------------------------------------------------

-- Tells an applicant about the employer's job. p_body names the job (its
-- title); p_plain says the same without it and is used when the employer is
-- limited toward the applicant (private.contact_refusal says 'restricted':
-- the applicant is under 18, the employer limited). With
-- p_daily, an unread notice of the same kind and title about the same job
-- from the last day is brought up to date in place (its text only) instead
-- of a new one, so there is at most one unread a day; once it was read, the
-- next change is told as a new notice. With p_cut too (a pay cut), the
-- change is a new notice anyway while fewer than three of that kind and
-- title about the job were made for the applicant in the last day: the
-- unread one may have been seen in the list, and a cut brought up to date
-- there would go unnoticed.
-- (A first version of this file had no p_cut; that one is dropped.)
drop function if exists private.job_notice(uuid, uuid, uuid, text, text, text, text, boolean);

create or replace function private.job_notice(p_worker uuid, p_employer uuid, p_link uuid, p_kind text,
                                              p_title text, p_body text, p_plain text, p_daily boolean,
                                              p_cut boolean default false)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_body text := case when private.contact_refusal(p_employer, p_worker, false) = 'restricted'
                      then p_plain else p_body end;
  v_id   uuid;
begin
  if current_setting('gigvanta.closing_for_block', true) = 'on' then return; end if;
  if p_daily and p_cut
     and (select count(*) from public.notifications n
           where n.user_id = p_worker and n.kind = p_kind and n.title = p_title
             and n.link_id is not distinct from p_link
             and n.created_at > now() - interval '1 day') < 3 then
    perform private.notify(p_worker, p_kind, p_title, v_body, p_link);
    return;
  end if;
  if p_daily then
    select n.id into v_id
      from public.notifications n
     where n.user_id = p_worker and n.kind = p_kind and n.title = p_title
       and n.link_id is not distinct from p_link
       and not n.read
       and n.created_at > now() - interval '1 day'
     order by n.created_at desc
     limit 1;
    if v_id is not null then
      update public.notifications n set body = left(coalesce(v_body, ''), 500)
       where n.id = v_id and n.body is distinct from left(coalesce(v_body, ''), 500);
      return;
    end if;
  end if;
  perform private.notify(p_worker, p_kind, p_title, v_body, p_link);
end;
$$;

revoke all on function private.job_notice(uuid, uuid, uuid, text, text, text, text, boolean, boolean)
  from public, anon, authenticated;

-- As in 20261217000100_ended_jobs.sql; every notice goes through
-- private.job_notice: without the title to an applicant the employer is
-- limited toward, and "Pay changed" and the employer's "Job closed" at most one
-- unread a day per job and applicant.
create or replace function private.jobs_after_update()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_cancelled uuid[] := '{}';   -- were accepted: their place is cancelled
  v_closed    uuid[] := '{}';   -- were pending: their application is closed
begin
  -- 1. A raised age limit closes the applications of workers now under it.
  if new.min_age > old.min_age then
    -- Wait for an accept or start still being saved, and keep any from
    -- starting until this is saved (section 3); the update below then reads
    -- the applications as they are now.
    perform private.lock_job_applications(new.id);
    perform set_config('gigvanta.closing_for_age', 'on', true);
    with under_age as (
      select a.id, a.worker_id, a.status as was
        from public.applications a
       where a.job_id = new.id and a.status in ('pending', 'accepted')
         and private.worker_max_age(a.worker_id) < new.min_age),
    closed as (
      update public.applications a set status = 'rejected'
        from under_age u
       where a.id = u.id and a.status = u.was
      returning a.worker_id, u.was)
    select coalesce(array_agg(worker_id) filter (where was = 'accepted'), '{}'),
           coalesce(array_agg(worker_id) filter (where was = 'pending'), '{}')
      into v_cancelled, v_closed
      from closed;
    perform set_config('gigvanta.closing_for_age', '', true);

    perform private.job_notice(w, new.employer_id, new.id, 'application_status', 'Place cancelled',
                               format('"%s" is now only open to people aged %s or over, so your place was cancelled.',
                                      new.title, new.min_age),
                               format('A job you applied to is now only open to people aged %s or over, '
                                      'so your place was cancelled.', new.min_age),
                               false)
       from unnest(v_cancelled) w;
    perform private.job_notice(w, new.employer_id, new.id, 'application_status', 'Application closed',
                               format('"%s" is now only open to people aged %s or over, so your application was closed.',
                                      new.title, new.min_age),
                               format('A job you applied to is now only open to people aged %s or over, '
                                      'so your application was closed.', new.min_age),
                               false)
       from unnest(v_closed) w;
  end if;

  -- 2. A real change of pay tells everyone still waiting or working (not
  -- those the age just closed out), at most one unread a day; a cut (or a
  -- new pay type) as a new notice, up to three a day.
  if new.payment_type is distinct from old.payment_type or new.payment is distinct from old.payment then
    -- (Without the title, without the amount too: the employer chooses it,
    -- and any 10-digit number can be a phone number.)
    perform private.job_notice(a.worker_id, new.employer_id, new.id, 'job', 'Pay changed',
                               format('The pay for "%s" is now %s.', new.title,
                                      private.format_pay(new.payment_type, new.payment)),
                               'The pay for a job you applied to has changed.',
                               true,
                               new.payment_type is distinct from old.payment_type or new.payment < old.payment)
       from public.applications a
      where a.job_id = new.id and a.status in ('pending', 'accepted', 'in_progress')
        and a.worker_id <> all (v_cancelled || v_closed);
  end if;

  -- 3. Closing an open job tells the people waiting on it. Closed by the
  -- nightly job (close_past_jobs) because its last day has passed, it says
  -- so, and the employer is told too. Closed by the employer, at most one
  -- unread a day.
  if old.status = 'open' and new.status = 'closed' then
    if coalesce(current_setting('gigvanta.closing_for_end', true), '') = 'on' then
      perform private.job_notice(a.worker_id, new.employer_id, new.id, 'job_closed', 'Job closed',
                                 format('"%s" is no longer taking applications. Its last day has passed.', new.title),
                                 'A job you applied to is no longer taking applications. Its last day has passed.',
                                 false)
         from public.applications a
        where a.job_id = new.id and a.status = 'pending';
      perform private.notify(new.employer_id, 'job_ended', 'Job ended',
                             format('"%s" has passed its last day and was closed.', new.title),
                             new.id);
    else
      perform private.job_notice(a.worker_id, new.employer_id, new.id, 'job_closed', 'Job closed',
                                 format('"%s" is no longer taking applications. The employer can still accept yours, '
                                        'or you can withdraw it from My applications.', new.title),
                                 'A job you applied to is no longer taking applications. The employer can still '
                                 'accept yours, or you can withdraw it from My applications.',
                                 true)
         from public.applications a
        where a.job_id = new.id and a.status = 'pending';
    end if;
  end if;
  return null;
end;
$$;

revoke all on function private.jobs_after_update() from public, anon, authenticated;

drop trigger if exists jobs_after_update on public.jobs;
create trigger jobs_after_update after update of min_age, payment, payment_type, status on public.jobs
  for each row execute function private.jobs_after_update();

-- As in 20261211001000_youth_safety_fixes.sql; an applicant the employer is
-- limited toward hears that the job is on hold without its title
-- (private.job_notice). The employer's own notice names it as before.
create or replace function private.tell_job_hidden(p_job uuid)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare v_job public.jobs%rowtype; v_worker uuid;
begin
  select * into v_job from public.jobs where id = p_job;
  if not found then return; end if;
  perform private.notify(v_job.employer_id, 'job_hidden', 'Job hidden after reports',
    format('"%s" was reported and is hidden. It takes no new applications or hires, and can''t be edited '
           'or deleted, until a Gigvanta moderator has reviewed it. Work already agreed can be finished.',
           v_job.title), p_job);
  for v_worker in select a.worker_id from public.applications a
                   where a.job_id = p_job and a.status in ('pending', 'accepted') loop
    perform private.job_notice(v_worker, v_job.employer_id, p_job, 'job_hidden', 'Job on hold',
      format('"%s" was reported and is hidden. Nobody new can be hired for it until a Gigvanta '
             'moderator has reviewed it.', v_job.title),
      'A job you applied to was reported and is hidden. Nobody new can be hired for it until a Gigvanta '
      'moderator has reviewed it.',
      false);
  end loop;
end;
$$;

revoke all on function private.tell_job_hidden(uuid) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 4. The employer's other notices, and a review's, where they may not write
-- -----------------------------------------------------------------------------

-- As in 20261224200000_review_safety.sql; what the employer does to an
-- application reaches the worker without the job's title when the employer
-- is limited toward them (private.contact_refusal says 'restricted').
create or replace function private.applications_after()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_job    public.jobs%rowtype;
  v_worker text;
  v_plain  boolean;
begin
  select * into v_job from public.jobs where id = new.job_id;
  select display_name into v_worker from public.profiles where id = new.worker_id;

  if tg_op = 'INSERT' then
    perform private.notify(v_job.employer_id, 'application', 'New application',
                           format('%s applied to "%s"', v_worker, v_job.title), new.job_id, new.worker_id);
    return null;
  end if;

  if new.status is distinct from old.status then
    -- What the worker is told names the job unless the employer is limited
    -- toward them.
    v_plain := private.contact_refusal(v_job.employer_id, new.worker_id, false) = 'restricted';
    if new.status = 'withdrawn' then
      perform private.notify(v_job.employer_id, 'application_withdrawn', 'Application withdrawn',
                             format('%s withdrew from "%s"', v_worker, v_job.title), new.job_id, new.worker_id);
    elsif new.status = 'pending' then
      -- reopened after a withdrawal -> employer
      perform private.notify(v_job.employer_id, 'application', 'New application',
                             format('%s applied again to "%s"', v_worker, v_job.title), new.job_id, new.worker_id);
    elsif new.status = 'rejected' and current_setting('gigvanta.closing_for_age', true) = 'on' then
      null;   -- jobs_after_update says why
    elsif new.status = 'rejected' and old.status = 'accepted' then
      perform private.notify(new.worker_id, 'application_status', 'Place cancelled',
                             case when v_plain then 'The employer cancelled your place on a job you applied to.'
                                  else format('The employer cancelled your place on %s.', v_job.title) end,
                             new.job_id);
    elsif new.status = 'cancelled' and new.cancelled_by = 'worker' then
      perform private.notify(v_job.employer_id, 'application_withdrawn', 'Work cancelled',
                             format('%s cancelled the work on "%s".', v_worker, v_job.title)
                               || coalesce(' Reason: ' || new.cancel_reason, ''),
                             new.job_id, new.worker_id);
    elsif new.status = 'cancelled' then
      -- (A reason is refused where the employer may not write: applications_guard_work.)
      perform private.notify(new.worker_id, 'application_status', 'Place cancelled',
                             case when v_plain then 'The employer cancelled the work on a job you applied to.'
                                  else format('The employer cancelled the work on "%s".', v_job.title) end
                               || coalesce(' Reason: ' || new.cancel_reason, ''),
                             new.job_id);
    else
      perform private.notify(new.worker_id, 'application_status',
                             case new.status
                               when 'accepted'    then 'Application accepted'
                               when 'rejected'    then 'Application rejected'
                               when 'in_progress' then 'Job started'
                               when 'completed'   then 'Job completed'
                               else 'Application updated' end,
                             case when v_plain then 'A job you applied to: ' || replace(new.status, '_', ' ')
                                  else format('"%s": %s', v_job.title, replace(new.status, '_', ' ')) end,
                             new.job_id);
    end if;

    if new.status = 'completed' then
      -- An hourly job is paid for the hours the employer confirmed.
      insert into public.transactions (application_id, amount, completed_at)
      values (new.id,
              case when v_job.payment_type = 'hourly' and new.hours is not null
                   then round(v_job.payment * new.hours, 2) else v_job.payment end,
              now())
      on conflict (application_id) do nothing;
    end if;
  end if;
  return null;
end;
$$;

revoke all on function private.applications_after() from public, anon, authenticated;

-- As in 20261217000200_shortlist_and_confirm.sql; without the title where
-- the employer is limited toward the worker.
create or replace function private.applications_shortlist_notice()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_new      int;
  v_title    text;
  v_employer uuid;
begin
  insert into private.shortlist_notices (application_id) values (new.id)
  on conflict (application_id) do nothing;
  get diagnostics v_new = row_count;
  if v_new > 0 then
    select j.title, j.employer_id into v_title, v_employer from public.jobs j where j.id = new.job_id;
    perform private.notify(new.worker_id, 'application_status', 'Shortlisted',
                           case when private.contact_refusal(v_employer, new.worker_id, false) = 'restricted'
                                then 'A job you applied to: shortlisted'
                                else format('"%s": shortlisted', v_title) end,
                           new.job_id);
  end if;
  return null;
end;
$$;

revoke all on function private.applications_shortlist_notice() from public, anon, authenticated;

-- As in 20261210000001_notification_actor.sql; without the reviewer's name
-- and the job's title where the reviewer is limited toward the person
-- reviewed. The reviewer is still the notice's actor (a block hides it).
create or replace function private.reviews_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_reviewer text; v_title text;
begin
  if private.contact_refusal(new.reviewer_id, new.target_id, false) = 'restricted' then
    perform private.notify(new.target_id, 'review', 'New review',
                           format('You were rated %s/5 for a job.', new.rating), new.job_id, new.reviewer_id);
    return null;
  end if;
  select display_name into v_reviewer from public.profiles where id = new.reviewer_id;
  select title into v_title from public.jobs where id = new.job_id;
  perform private.notify(new.target_id, 'review', 'New review',
                         format('%s rated you %s/5 for "%s"', v_reviewer, new.rating, v_title), new.job_id,
                         new.reviewer_id);
  return null;
end;
$$;

revoke all on function private.reviews_after_insert() from public, anon, authenticated;

-- A review's comment is text to the person reviewed: refused where the
-- reviewer is limited toward them ('restricted': they are under 18). The stars alone still go. Triggers run
-- before row-level security, so this answers only for a review that would
-- otherwise be saved (the policy's own conditions: the caller's review of
-- the other one on a completed job of the two, neither blocking the other);
-- any other is left to the policy, which refuses it the same way whoever it
-- is about. Otherwise the refusal would tell anyone whether someone is
-- under 18.
create or replace function private.reviews_comment_check()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if private.from_client()
     and coalesce(btrim(new.comment), '') <> ''
     and new.reviewer_id = auth.uid()
     and new.reviewer_id is distinct from new.target_id
     and private.can_review(new.job_id, new.target_id)
     and not public.is_blocked(new.reviewer_id, new.target_id)
     and private.contact_refusal(new.reviewer_id, new.target_id, false) = 'restricted' then
    raise exception using errcode = '42501', hint = 'comment_refused',
      message = 'You can''t write to this person, so the review can only be left without a comment.';
  end if;
  return new;
end;
$$;

revoke all on function private.reviews_comment_check() from public, anon, authenticated;

drop trigger if exists reviews_comment_check on public.reviews;
create trigger reviews_comment_check before insert on public.reviews
  for each row execute function private.reviews_comment_check();

-- -----------------------------------------------------------------------------
-- 5. Comments: a limited account writes nothing to people under 18 there
-- -----------------------------------------------------------------------------

-- A comment on someone's post reaches them as a notice with its text, and
-- stays under their post. A limited account may write neither to someone
-- under 18 that way, nor change the text of a comment it wrote there before.
-- (Refused before the rate limit: name order. A new comment is refused so
-- only on a post the caller may comment on, as its own author, and other
-- ones are left to row-level security, which refuses them the same way
-- whoever wrote the post. Signed out, nobody sees a post by someone under
-- 18, so the refusal tells nothing new.)
create or replace function private.post_comments_safety()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_author uuid;
begin
  if not private.from_client() then
    return new;
  end if;
  if tg_op = 'UPDATE' and (new.deleted or new.body is not distinct from old.body) then
    return new;
  end if;
  if tg_op = 'INSERT'
     and (new.author_id is distinct from auth.uid() or not private.post_visible(new.post_id)) then
    return new;   -- row-level security decides
  end if;
  select p.author_id into v_author from public.posts p where p.id = new.post_id;
  if v_author is not null and v_author <> new.author_id
     and private.contact_refusal(new.author_id, v_author, false) = 'restricted' then
    raise exception using errcode = '42501', hint = 'restricted',
      message = 'After several reports this account can''t comment on posts by people under 18 until a moderator '
                'has reviewed them.';
  end if;
  return new;
end;
$$;

revoke all on function private.post_comments_safety() from public, anon, authenticated;

drop trigger if exists post_comments_safety on public.post_comments;
create trigger post_comments_safety before insert or update of body on public.post_comments
  for each row execute function private.post_comments_safety();

-- -----------------------------------------------------------------------------
-- 6. Emails name no job its employer may not write about to the recipient
-- -----------------------------------------------------------------------------

-- As in 20261224000000_moderation_emails.sql; the job's title (read when the
-- email is sent) is left out, so the line's .nojob twin is used, when the
-- job's employer is limited toward the recipient (they are under 18).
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
           'job', case when (n.kind in ('application', 'application_status', 'job_hidden')
                             or (n.kind = 'moderation' and n.title = 'Job edited by a moderator'))
                        and not exists (select 1 from public.jobs j
                                         where j.id = n.link_id and j.employer_id <> p_user
                                           and private.contact_refusal(j.employer_id, p_user, false) = 'restricted')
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
-- 7. A limited account can't change its name
-- -----------------------------------------------------------------------------

-- A limited account's name is shown live wherever it wrote before: the chat
-- list and chats of people under 18 among them. So it can't change its name
-- (its full name, from which the shown name is made) until the limit is
-- lifted. A shortened name (private_profile) is still the same name.
create or replace function private.private_details_name_lock()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if private.from_client()
     and new.full_name is distinct from old.full_name
     and private.is_restricted(new.user_id) then
    raise exception using errcode = '42501', hint = 'name_locked',
      message = 'After several reports this account can''t change its name until a moderator has reviewed them.';
  end if;
  return new;
end;
$$;

revoke all on function private.private_details_name_lock() from public, anon, authenticated;

drop trigger if exists private_details_name_lock on public.private_details;
create trigger private_details_name_lock before update of full_name on public.private_details
  for each row execute function private.private_details_name_lock();

-- As in 20261211010000_notification_names.sql, unchanged: a new name reaches
-- every notice the account caused. A first version of this file kept the old
-- name in the notices of people under 18 while the account was limited, so
-- an operator's clean-up of an offending name, or the account's switch to a
-- private profile, never reached them. The account itself can't change its
-- name while limited (private_details_name_lock), so nothing of its own gets
-- through here.
create or replace function private.profiles_rename_notifications()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  perform private.attribute_notifications(new.id);
  perform private.rename_in_notifications(new.id, old.display_name, new.display_name);
  return null;
end;
$$;

revoke all on function private.profiles_rename_notifications() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 8. A deleted reported job keeps its account in the moderators' queue
-- -----------------------------------------------------------------------------

-- As in 20261224200000_review_safety.sql; the account a report's copy
-- recorded (private.report_snapshots.owner_id) is the last fallback, so a
-- job (or post, comment, review) its owner deleted before a moderator saw
-- it still names its account. The newest copy wins: a client-chosen id can
-- come back.
create or replace function private.report_target_owner(p_kind text, p_target uuid)
returns uuid
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce(
           case p_kind
             when 'job'     then coalesce((select j.employer_id from public.jobs j where j.id = p_target),
                                          (select h.employer_id from private.hidden_jobs h where h.job_id = p_target),
                                          (private.retained_report_target('job', p_target) ->> 'employer_id')::uuid)
             when 'post'    then coalesce((select p.author_id from public.posts p where p.id = p_target),
                                          (private.retained_report_target('post', p_target) ->> 'author_id')::uuid)
             when 'comment' then coalesce((select c.author_id from public.post_comments c where c.id = p_target),
                                          (private.retained_report_target('comment', p_target) ->> 'author_id')::uuid)
             when 'message' then coalesce((select m.sender_id from public.messages m where m.id = p_target),
                                          (private.retained_report_target('message', p_target) ->> 'sender_id')::uuid)
             when 'review'  then coalesce((select rv.reviewer_id from public.reviews rv where rv.id = p_target),
                                          (private.retained_report_target('review', p_target) ->> 'reviewer_id')::uuid)
             when 'user'    then p_target
           end,
           case when p_kind <> 'user' then
             (select s.owner_id from private.report_snapshots s join public.reports r on r.id = s.report_id
               where r.target_kind = p_kind and r.target_id = p_target and s.owner_id is not null
               order by r.created_at desc
               limit 1)
           end);
$$;

revoke all on function private.report_target_owner(text, uuid) from public, anon, authenticated;
grant execute on function private.report_target_owner(text, uuid) to service_role;

-- -----------------------------------------------------------------------------
-- 9. A limited employer's job text is no board for applicants under 18
-- -----------------------------------------------------------------------------

-- Whether someone under 18 reads this job's text as its applicant (any
-- status: My applications lists them all) or beside a chat about it.
create or replace function private.job_read_by_minors(p_job uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from public.applications a
                  where a.job_id = p_job and private.is_minor(a.worker_id))
      or exists (select 1 from public.conversations c
                  where c.job_id = p_job and (private.is_minor(c.user_a) or private.is_minor(c.user_b)));
$$;

revoke all on function private.job_read_by_minors(uuid) from public, anon, authenticated;

-- A job's title, description, skills and duration are the employer's own
-- words, read live by its applicants (a closed job by nobody else), and so
-- are its other fields the employer picks: the pay and its type (a pay of
-- 777123456 reads "777 123 456 Kč/h" on the job's page, as a phone number is
-- written, and each change pings them "Pay changed"), the dates, weekdays
-- and times, the location, category, experience, duration kind and remote
-- tick, and the minimum age. A limited employer can't change any of them
-- while someone under 18 applied to the job or chats about it (nor give a
-- new job the id of a deleted one: private.jobs_deleted_id_check, below,
-- refuses that to every account). Closing, opening, raising the minimum age (it
-- only closes applications of those too young), deleting and a moderator's
-- edit (public.admin_update_job: its caller is never the employer) stay
-- allowed. Once the limit is lifted, it can. The employer already hears
-- 'restricted' toward these applicants, so the refusal tells nothing new.
-- (What jobs_online_remote and jobs_legacy_category set on their own, the
-- remote tick of an online job and a legacy category's new name, is no
-- change by the employer: both sides are compared as those triggers leave
-- them.)
create or replace function private.jobs_text_lock()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_locked boolean;
begin
  if not private.from_client() or auth.uid() is distinct from new.employer_id
     or not private.is_restricted(new.employer_id) then
    return new;
  end if;
  if tg_op = 'UPDATE' then
    if (new.title, new.description, new.skills, new.duration, new.location,
        case when new.category = 'Social media' then 'Social media management' else new.category end,
        new.experience_level, new.duration_kind, coalesce(new.remote, false) or new.location = 'Online',
        new.payment, new.payment_type, new.schedule_kind, new.start_date, new.end_date, new.weekdays,
        new.start_time, new.end_time)
       is not distinct from
       (old.title, old.description, old.skills, old.duration, old.location,
        case when old.category = 'Social media' then 'Social media management' else old.category end,
        old.experience_level, old.duration_kind, coalesce(old.remote, false) or old.location = 'Online',
        old.payment, old.payment_type, old.schedule_kind, old.start_date, old.end_date, old.weekdays,
        old.start_time, old.end_time)
       and (new.min_age is not distinct from old.min_age
            or (new.min_age is not null and (old.min_age is null or new.min_age > old.min_age))) then
      return new;
    end if;
    v_locked := private.job_read_by_minors(old.id);
  end if;
  if v_locked then
    raise exception using errcode = '42501', hint = 'job_text_locked',
      message = 'After several reports this account can''t change a job people under 18 applied to or chat '
                'about (its text, pay, dates or other details) until a moderator has reviewed them. You can '
                'still close it, raise its minimum age or delete it.';
  end if;
  return new;
end;
$$;

revoke all on function private.jobs_text_lock() from public, anon, authenticated;

drop trigger if exists jobs_text_lock on public.jobs;
create trigger jobs_text_lock
  before update of title, description, skills, duration, location, category, experience_level,
    duration_kind, remote, payment, payment_type, schedule_kind, start_date, end_date, weekdays, start_time,
    end_time, min_age
  on public.jobs
  for each row execute function private.jobs_text_lock();

-- A deleted job's id is never a job's again (from a client). Old notices
-- link to it (and the website shows them with the job's title as it is now),
-- emails name the job it links to when they are sent, and kept chats
-- (former_job_id) point at it: a new job under it, whoever posts it, would
-- put that account's title into them. Clients may choose a job's id, so an
-- AFTER DELETE trigger keeps every deleted id here (nothing else: no text,
-- no account) and an AFTER INSERT trigger refuses a client's insert of one
-- (409, as for an id others reported: private.reported_id_guard). AFTER
-- INSERT, not BEFORE: an insert or upsert racing the job's deletion waits
-- for it at the unique index, and only then inserts; this check runs after
-- that, with a snapshot of its own, so it sees the deletion's id here (a
-- BEFORE trigger would still see the job and let it through). The server's
-- own writes (service key, other triggers) aren't refused; none re-inserts a
-- job today. The desktop app re-sends an insert it never heard back about
-- under the same id: refused, it finds no job under it and removes its copy,
-- as for any refused insert (the job was deleted meanwhile).
create table if not exists private.deleted_job_ids (
  job_id     uuid primary key,
  deleted_at timestamptz not null default now()
);

revoke all on table private.deleted_job_ids from public, anon, authenticated;

create or replace function private.jobs_deleted_id()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  insert into private.deleted_job_ids (job_id) values (old.id) on conflict (job_id) do nothing;
  return null;
end;
$$;

revoke all on function private.jobs_deleted_id() from public, anon, authenticated;

drop trigger if exists jobs_deleted_id on public.jobs;
create trigger jobs_deleted_id after delete on public.jobs
  for each row execute function private.jobs_deleted_id();

create or replace function private.jobs_deleted_id_check()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if private.from_client() and exists (select 1 from private.deleted_job_ids d where d.job_id = new.id) then
    raise exception using errcode = '23505',
      message = 'this id is already in use: it was a deleted job''s',
      detail = 'A deleted job''s id can''t be used for a new job. Leave the id out and the server picks one.';
  end if;
  return null;
end;
$$;

revoke all on function private.jobs_deleted_id_check() from public, anon, authenticated;

drop trigger if exists jobs_deleted_id_check on public.jobs;
create trigger jobs_deleted_id_check after insert on public.jobs
  for each row execute function private.jobs_deleted_id_check();

-- Jobs deleted before this file: the ids that notices (of the kinds that
-- link to a job) or kept chats still point at. (A notice's link that is a
-- post's or a review's id instead, of a moderation or review notice, is no
-- job's id either way.)
insert into private.deleted_job_ids (job_id)
select distinct x.id
  from (select n.link_id as id from public.notifications n
         where n.link_id is not null
           and n.kind in ('application', 'application_status', 'application_withdrawn', 'job', 'job_age_rules',
                          'job_closed', 'job_ended', 'job_hidden', 'job_removed', 'moderation', 'review')
        union all
        select c.former_job_id from public.conversations c where c.former_job_id is not null) x
 where not exists (select 1 from public.jobs j where j.id = x.id)
on conflict (job_id) do nothing;

-- -----------------------------------------------------------------------------
-- 10. A later birth year's notices name no job of a limited employer
-- -----------------------------------------------------------------------------

-- As in 20261220000000_age_rechecks.sql; the worker's notices go without the
-- job's title when its employer is limited toward them (private.contact_refusal
-- says 'restricted': under 18 with the new year). The employer's own notice
-- names the job as before.
create or replace function private.private_details_age_rules()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_new_age int;
  v_old_age int;
  v_job_id  uuid;
  v_job     public.jobs%rowtype;
  v_row     record;
  v_plain   boolean;
begin
  -- Only a year that is new or later: an earlier or cleared one makes nobody
  -- fit less.
  if new.birth_year is null
     or (tg_op = 'UPDATE' and old.birth_year is not null and new.birth_year <= old.birth_year) then
    return null;
  end if;
  v_new_age := private.worker_max_age(new.user_id);
  if v_new_age >= 999 then
    return null;                               -- not a worker
  end if;
  v_old_age := case when tg_op = 'UPDATE' and old.birth_year is not null
                    then v_new_age + (new.birth_year - old.birth_year) else 999 end;

  for v_job_id in
    select distinct a.job_id from public.applications a
     where a.worker_id = new.user_id and a.status in ('pending', 'accepted', 'in_progress')
     order by a.job_id
  loop
    -- The job first, then its applications, the order a job's own update
    -- takes (lock_job_applications). Read after the lock: as it is now.
    select * into v_job from public.jobs j where j.id = v_job_id for share;
    continue when not found or private.age_fits_job(v_new_age, v_job);
    perform private.lock_job_applications(v_job.id);
    v_plain := private.contact_refusal(v_job.employer_id, new.user_id, false) = 'restricted';

    perform set_config('gigvanta.closing_for_age', 'on', true);
    for v_row in
      update public.applications a set status = 'rejected'
        from (select x.id, x.status from public.applications x
               where x.job_id = v_job.id and x.worker_id = new.user_id
                 and x.status in ('pending', 'accepted')) u
       where a.id = u.id and a.status = u.status
      returning u.status as was
    loop
      if v_row.was = 'accepted' then
        perform private.notify(new.user_id, 'application_status', 'Place cancelled',
                               case when v_plain
                                    then 'A job you applied to has age rules that you no longer meet after the change '
                                         'to your year of birth, so your place was cancelled.'
                                    else format('"%s" has age rules that you no longer meet after the change to your '
                                                'year of birth, so your place was cancelled.', v_job.title) end,
                               v_job.id);
      else
        perform private.notify(new.user_id, 'application_status', 'Application closed',
                               case when v_plain
                                    then 'A job you applied to has age rules that you no longer meet after the change '
                                         'to your year of birth, so your application was closed.'
                                    else format('"%s" has age rules that you no longer meet after the change to your '
                                                'year of birth, so your application was closed.', v_job.title) end,
                               v_job.id);
      end if;
    end loop;
    perform set_config('gigvanta.closing_for_age', '', true);

    -- Work in progress goes on; told once, when this change made it not fit.
    if private.age_fits_job(v_old_age, v_job)
       and exists (select 1 from public.applications a
                    where a.job_id = v_job.id and a.worker_id = new.user_id and a.status = 'in_progress') then
      perform private.notify(v_job.employer_id, 'job_age_rules', 'Age rules not met',
                             format('Someone working on "%s" no longer meets the job''s age rules. Give them no '
                                    'work outside what the rules allow, and press Confirm completion in My jobs '
                                    'when their work is done, or now to end it.', v_job.title),
                             v_job.id);
      perform private.notify(new.user_id, 'application_status', 'Age rules not met',
                             case when v_plain
                                  then 'A job you applied to has age rules that you no longer meet after the change to '
                                       'your year of birth. You can only do work the rules allow; the employer was '
                                       'asked to confirm completion once that is done, or now to end the work.'
                                  else format('"%s" has age rules that you no longer meet after the change to your year '
                                              'of birth. You can only do work the rules allow; the employer was asked to '
                                              'confirm completion once that is done, or now to end the work.', v_job.title) end,
                             v_job.id);
    end if;
  end loop;
  return null;
end;
$$;

revoke all on function private.private_details_age_rules() from public, anon, authenticated;
