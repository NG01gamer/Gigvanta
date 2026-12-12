-- Reviews are moderated, an employer reviews only work that happened, and
-- work under way can be cancelled.
--
-- 1. Reviews can be reported, hidden and removed. An abusive review (also
--    one about someone aged 15 to 17, which anyone could read) stayed up for
--    good: reports had no 'review' target, reviews no hidden flag, and no
--    moderator or admin function handled them. Now:
--    * reports.target_kind takes 'review'. Anyone signed in can report a
--      review, its subject too; its reviewer's own report is closed when
--      filed, as for everything else.
--    * reviews.hidden: three reporters hide a review, exactly as a post
--      (counted the same way: once per person, not the reviewer, not
--      dismissed reports), with no notice to anyone. Moderators decide in
--      Reports through moderation_resolve / mod_resolve_report: Restore
--      shows it again, Uphold keeps it hidden; the reporters are told.
--      Nobody decides about a review they wrote or one about them
--      (own_case). moderation_queue shows it as "<stars>/5" and the
--      comment, and gains `about_id` (whom a review is about) at the end.
--    * reviews.deleted and rpc/admin_delete_review {p_review, p_reason}:
--      an admin removes a review for good; its reviewer is told
--      (`moderation`, "Review removed by a moderator", with the start of the
--      comment, or its stars when it has none) and the log row's details are
--      {"excerpt": ...}, as for a post. The row and its text stay for the
--      moderators; nobody but its reviewer reads it any more.
--    * A hidden or removed review is left out for everyone but its reviewer
--      (row-level security), out of public_jobs' rating and count for
--      everyone, and out of `reviews_received` in rpc/export_my_data (the
--      person it is about doesn't get it in their download either). Clients
--      can't set either flag. A reported review is kept when an account
--      deletion removes it, and its id can't be taken by a new review, as
--      for posts.
-- 2. An employer reviewed an applicant who never worked: Accept, Start and
--    Confirm completion took a minute, with no date check, and a PATCH from
--    pending to completed did the same. Now an employer reviews a worker
--    only once the worker has confirmed the job happened
--    (applications.worker_confirmed_at, rpc/confirm_completed): before
--    that, 403 hint not_confirmed. A worker's review of the employer is as
--    before. And no client moves an application to in_progress or completed
--    before the job's first day (jobs.start_date, when it has one): 403
--    hint before_start.
-- 3. Work under way could only be completed, so a job that fell through
--    recorded a payment and opened reviews. Either side now cancels it:
--    in_progress -> cancelled (applications.status), with an optional
--    reason (applications.cancel_reason, at most 150 characters, spaces
--    folded; 400 reason_long over it), and the server records who
--    (applications.cancelled_by, 'worker' or 'employer'). Cancelled is
--    final: no payment, no reviews, no confirmation. The other side is
--    told: the worker "Place cancelled" (emailed as before, without the
--    reason), the employer `application_withdrawn` "Work cancelled" (not
--    emailed), each with the reason when one was given. The reason is a
--    message to the other side, so it is refused (403 hint reason_refused;
--    cancelling without one still works) where the two can't write to each
--    other: across a block, and from an adult to someone under 18 when
--    private.contact_refusal says no (an account limited after reports).
--
-- Redefined from their newest bodies: private.applications_guard
-- (20261204000000_qa_fixes.sql), private.applications_after
-- (20261210000001_notification_actor.sql), private.can_review
-- (20261202000000_microwork.sql), private.reports_auto_hide,
-- private.report_target_live, private.reports_snapshot and the
-- moderation_queue view (20261213000100_own_reports_closed_and_job_chat_checks.sql),
-- private.report_target_owner and private.report_snapshot_text
-- (20261213000000_report_versions_and_age_corrections.sql),
-- private.report_target_live_of and private.reported_id_guard
-- (20261213000200_own_report_backfill_and_reused_ids.sql),
-- private.keep_reported_row (20261215000000_report_lookups_by_uuid.sql),
-- public.moderation_resolve (20261212000100_account_deletion_keeps_reports.sql),
-- public.mod_report_queue and public.mod_resolve_report
-- (20261214000000_moderators.sql), private.notification_names_as and
-- private.notification_name_slot (20261211010000_notification_names.sql),
-- public.export_my_data (20261217000400_saved_searches.sql) and public_jobs
-- (20261217000000_job_schedules.sql). Columns are added at
-- the end of their tables, so `select=*` keeps every key the released apps
-- read. Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Columns and the report target
-- -----------------------------------------------------------------------------

alter table public.reviews add column if not exists hidden boolean not null default false;
alter table public.reviews add column if not exists deleted boolean not null default false;
-- anon reads reviews by named columns (20261202000000_microwork.sql); the
-- website's `select=*` and its filters on the flags need these two.
grant select (hidden, deleted) on public.reviews to anon;

alter table public.reports drop constraint if exists reports_target_kind_check;
alter table public.reports add constraint reports_target_kind_check
  check (target_kind in ('job', 'user', 'message', 'post', 'comment', 'review'));

alter table public.applications drop constraint if exists applications_status_check;
alter table public.applications add constraint applications_status_check
  check (status in ('pending', 'accepted', 'rejected', 'in_progress', 'completed', 'withdrawn', 'cancelled'));
alter table public.applications add column if not exists cancel_reason text;
alter table public.applications add column if not exists cancelled_by text;
alter table public.applications drop constraint if exists applications_cancel_reason_check;
alter table public.applications add constraint applications_cancel_reason_check
  check (cancel_reason is null or char_length(cancel_reason) between 1 and 150);
alter table public.applications drop constraint if exists applications_cancelled_by_check;
alter table public.applications add constraint applications_cancelled_by_check
  check (cancelled_by is null or cancelled_by in ('worker', 'employer'));

-- -----------------------------------------------------------------------------
-- 2. Reviews: what a client may write, who reads them
-- -----------------------------------------------------------------------------

-- "<stars>/5", then the comment on its own line when there is one: how a
-- review reads in the moderators' queue and in what its reports keep.
create or replace function private.review_text(p_rating int, p_comment text)
returns text
language sql immutable
set search_path = ''
as $$
  select p_rating::text || '/5' || case when coalesce(p_comment, '') <> '' then E'\n' || p_comment else '' end;
$$;

revoke all on function private.review_text(int, text) from public, anon, authenticated;
grant execute on function private.review_text(int, text) to service_role;

-- Whom a review is about: from the row, else from the copy kept when an
-- account deletion removed it.
create or replace function private.review_subject(p_review uuid)
returns uuid
language sql stable security definer
set search_path = ''
as $$
  select coalesce((select rv.target_id from public.reviews rv where rv.id = p_review),
                  private.canonical_uuid(private.retained_report_target('review', p_review) ->> 'target_id'));
$$;

revoke all on function private.review_subject(uuid) from public, anon, authenticated;
grant execute on function private.review_subject(uuid) to service_role;

-- BEFORE INSERT: the flags are the moderators'; an employer's review of a
-- worker waits for the worker's confirmation (the policy refuses it too,
-- through private.can_review; this says why).
create or replace function private.reviews_guard()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if private.from_client() then
    new.hidden := false;
    new.deleted := false;
    if exists (select 1
                 from public.applications a
                 join public.jobs j on j.id = a.job_id
                where a.job_id = new.job_id
                  and j.employer_id = new.reviewer_id
                  and a.worker_id = new.target_id
                  and a.status = 'completed'
                  and a.worker_confirmed_at is null) then
      raise exception using errcode = '42501', hint = 'not_confirmed',
        message = 'You can review this person once they have confirmed that the job happened.';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function private.reviews_guard() from public, anon, authenticated;

drop trigger if exists reviews_guard on public.reviews;
create trigger reviews_guard before insert on public.reviews
  for each row execute function private.reviews_guard();

-- As in 20261202000000_microwork.sql; the employer only once the worker has
-- confirmed the job happened.
create or replace function private.can_review(p_job uuid, p_target uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.applications a join public.jobs j on j.id = a.job_id
     where a.job_id = p_job and a.status = 'completed'
       and ((a.worker_id = auth.uid() and j.employer_id = p_target)
         or (j.employer_id = auth.uid() and a.worker_id = p_target and a.worker_confirmed_at is not null)));
$$;

revoke all on function private.can_review(uuid, uuid) from public, anon, authenticated;
grant execute on function private.can_review(uuid, uuid) to authenticated, service_role;

-- As in 20261203000000_content_moderation.sql, without hidden and removed
-- reviews; their reviewer still reads them, flagged, as an author reads a
-- hidden post.
drop policy if exists reviews_select_anon on public.reviews;
create policy reviews_select_anon on public.reviews
  for select to anon
  using (not hidden and not deleted
         and exists (select 1 from public.profiles pr where pr.id = reviewer_id and not pr.private_profile)
         and exists (select 1 from public.profiles pr where pr.id = target_id and not pr.private_profile));
drop policy if exists reviews_select_auth on public.reviews;
create policy reviews_select_auth on public.reviews
  for select to authenticated
  using (reviewer_id = (select auth.uid()) or (not hidden and not deleted));

-- As in 20261217000000_job_schedules.sql; the rating counts only the
-- reviews shown (also for a reviewer, who reads their own hidden one).
create or replace view public.public_jobs with (security_invoker = on) as
select j.id,
       j.employer_id,
       p.display_name                  as employer_name,
       p.avatar_color                  as employer_avatar_color,
       r.avg_rating                    as employer_rating,
       coalesce(r.review_count, 0)     as employer_review_count,
       j.title, j.description, j.category, j.location,
       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.min_age,
       j.created_at, j.updated_at,
       j.duration_kind, j.experience_level,
       p.verification                  as employer_verification,
       p.verified_company_name         as employer_company_name,
       j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time, j.end_time
  from public.jobs j
  join public.profiles p on p.id = j.employer_id
  left join lateral (
    select round(avg(rv.rating)::numeric, 2) as avg_rating, count(*)::int as review_count
      from public.reviews rv where rv.target_id = j.employer_id and not rv.hidden and not rv.deleted
  ) r on true
 where j.status = 'open' and not j.hidden;

grant select on public.public_jobs to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 3. Reports on reviews: owner, snapshot, hiding, kept rows, reused ids
-- -----------------------------------------------------------------------------

-- As in 20261213000000_report_versions_and_age_corrections.sql, with reviews
-- (their reviewer).
create or replace function private.report_target_owner(p_kind text, p_target uuid)
returns uuid
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case p_kind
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
         end;
$$;

revoke all on function private.report_target_owner(text, uuid) from public, anon, authenticated;
grant execute on function private.report_target_owner(text, uuid) to service_role;

-- As in 20261213000100_own_reports_closed_and_job_chat_checks.sql, with reviews.
create or replace function private.report_target_live(p_kind text, p_target uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case p_kind
           when 'job'     then exists (select 1 from public.jobs j where j.id = p_target)
           when 'post'    then exists (select 1 from public.posts p where p.id = p_target)
           when 'comment' then exists (select 1 from public.post_comments c where c.id = p_target)
           when 'user'    then exists (select 1 from public.profiles pr where pr.id = p_target)
           when 'message' then exists (select 1 from public.messages m where m.id = p_target)
           when 'review'  then exists (select 1 from public.reviews rv where rv.id = p_target)
           else true
         end;
$$;

revoke all on function private.report_target_live(text, uuid) from public, anon, authenticated;
grant execute on function private.report_target_live(text, uuid) to service_role;

-- As in 20261213000200_own_report_backfill_and_reused_ids.sql, with reviews.
create or replace function private.report_target_live_of(p_kind text, p_target uuid, p_owner uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case
           when p_owner is null then private.report_target_live(p_kind, p_target)
           else case p_kind
                  when 'job'     then exists (select 1 from public.jobs j
                                               where j.id = p_target and j.employer_id = p_owner)
                  when 'post'    then exists (select 1 from public.posts p
                                               where p.id = p_target and p.author_id = p_owner)
                  when 'comment' then exists (select 1 from public.post_comments c
                                               where c.id = p_target and c.author_id = p_owner)
                  when 'user'    then p_target = p_owner
                                      and exists (select 1 from public.profiles pr where pr.id = p_target)
                  when 'message' then exists (select 1 from public.messages m
                                               where m.id = p_target and m.sender_id = p_owner)
                  when 'review'  then exists (select 1 from public.reviews rv
                                               where rv.id = p_target and rv.reviewer_id = p_owner)
                  else true
                end
         end;
$$;

revoke all on function private.report_target_live_of(text, uuid, uuid) from public, anon, authenticated;
grant execute on function private.report_target_live_of(text, uuid, uuid) to service_role;

-- As in 20261213000000_report_versions_and_age_corrections.sql, with reviews.
create or replace function private.report_snapshot_text(p_kind text, p_content jsonb)
returns text
language sql immutable
set search_path = public, pg_temp
as $$
  select case p_kind
           when 'job'    then (p_content ->> 'title') || E'\n' || (p_content ->> 'description')
           when 'user'   then p_content ->> 'bio'
           when 'review' then private.review_text((p_content ->> 'rating')::int, p_content ->> 'body')
           else p_content ->> 'body'
         end;
$$;

revoke all on function private.report_snapshot_text(text, jsonb) from public, anon, authenticated;
grant execute on function private.report_snapshot_text(text, jsonb) to service_role;

-- As in 20261213000100_own_reports_closed_and_job_chat_checks.sql; a
-- report on a review keeps its stars and comment.
create or replace function private.reports_snapshot()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_content jsonb;
begin
  if new.own then
    return null;
  end if;
  v_content := case new.target_kind
    when 'post'    then (select jsonb_build_object('body', p.body) from public.posts p where p.id = new.target_id)
    when 'comment' then (select jsonb_build_object('body', c.body) from public.post_comments c where c.id = new.target_id)
    when 'job'     then (select jsonb_build_object('title', j.title, 'description', j.description)
                           from public.jobs j where j.id = new.target_id)
    when 'user'    then (select jsonb_build_object('bio', pr.bio) from public.profiles pr where pr.id = new.target_id)
    when 'review'  then (select jsonb_build_object('rating', rv.rating, 'body', rv.comment)
                           from public.reviews rv where rv.id = new.target_id)
  end;   -- messages can't be changed
  if v_content is not null then
    insert into private.report_snapshots (report_id, content, owner_id)
    values (new.id, v_content, private.report_target_owner(new.target_kind, new.target_id))
    on conflict (report_id) do nothing;
  end if;
  return null;
end;
$$;

revoke all on function private.reports_snapshot() from public, anon, authenticated;

-- As in 20261213000100_own_reports_closed_and_job_chat_checks.sql; three
-- reporters hide a review as they hide a post.
create or replace function private.reports_auto_hide()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_owner uuid; v_count int;
begin
  if new.own then return null; end if;
  if new.target_kind in ('user', 'message') then
    v_owner := private.reported_account(new.target_kind, new.target_id);
    if v_owner is not null and private.account_reporters(v_owner) >= 3 then
      perform private.restrict_account(v_owner, 'reports');
    end if;
    return null;
  end if;

  if new.target_kind = 'job' then
    select employer_id into v_owner from public.jobs where id = new.target_id;
  elsif new.target_kind = 'post' then
    select author_id into v_owner from public.posts where id = new.target_id;
  elsif new.target_kind = 'comment' then
    select author_id into v_owner from public.post_comments where id = new.target_id;
  elsif new.target_kind = 'review' then
    select reviewer_id into v_owner from public.reviews where id = new.target_id;
  else
    return null;
  end if;
  if v_owner is null then return null; end if;

  select count(distinct private.reporter_key(reporter_id, former_reporter_id)) into v_count
    from public.reports
   where target_kind = new.target_kind and target_id = new.target_id
     and not own
     and resolution is distinct from 'dismissed';
  if v_count < 3 then return null; end if;

  if new.target_kind = 'job' then
    update public.jobs set hidden = true where id = new.target_id and not hidden;
  elsif new.target_kind = 'post' then
    update public.posts set hidden = true where id = new.target_id and not hidden;
  elsif new.target_kind = 'review' then
    update public.reviews set hidden = true where id = new.target_id and not hidden;
  else
    update public.post_comments set hidden = true where id = new.target_id and not hidden;
  end if;
  return null;
end;
$$;

revoke all on function private.reports_auto_hide() from public, anon, authenticated;

-- As in 20261215000000_report_lookups_by_uuid.sql; a reported review an
-- account deletion removes is kept too.
create or replace function private.keep_reported_row()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_account uuid;
  v_kind    text := case tg_table_name when 'messages' then 'message' when 'post_comments' then 'comment'
                                       when 'posts' then 'post' when 'jobs' then 'job'
                                       when 'reviews' then 'review' else 'user' end;
  v_record  jsonb := to_jsonb(old);
begin
  select d.account_id into v_account from private.deleted_accounts d
   where d.account_id = private.canonical_uuid(current_setting('gigvanta.deleting_account', true));
  if v_account is null
     or not exists (select 1 from public.reports r
                     where r.target_kind = v_kind and r.target_id = old.id and not r.own) then
    return old;
  end if;
  if v_kind = 'user' then
    v_record := v_record - 'display_name';
  end if;
  insert into private.retained_records (account_id, kind, record)
  values (v_account, 'reported_' || v_kind, v_record);
  return old;
end;
$$;

revoke all on function private.keep_reported_row() from public, anon, authenticated;

drop trigger if exists keep_reported_row on public.reviews;
create trigger keep_reported_row before delete on public.reviews
  for each row execute function private.keep_reported_row();

-- As in 20261213000200_own_report_backfill_and_reused_ids.sql, with reviews
-- (their reviewer).
create or replace function private.reported_id_guard()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_kind  text := case tg_table_name when 'jobs' then 'job' when 'posts' then 'post'
                                     when 'reviews' then 'review' else 'comment' end;
  v_owner uuid := case tg_table_name when 'jobs' then (to_jsonb(new) ->> 'employer_id')::uuid
                                     when 'reviews' then (to_jsonb(new) ->> 'reviewer_id')::uuid
                                     else (to_jsonb(new) ->> 'author_id')::uuid end;
begin
  if private.report_target_live(v_kind, new.id) then
    return new;   -- an upsert of a row that is there: its own checks apply
  end if;
  if exists (select 1 from public.reports r
              where r.target_kind = v_kind and r.target_id = new.id
                and not (r.own and r.reporter_id is not distinct from v_owner)
                and not exists (select 1 from private.report_snapshots s
                                 where s.report_id = r.id and s.owner_id = v_owner)) then
    raise exception 'this id is already in use' using errcode = '23505';
  end if;
  return new;
end;
$$;

revoke all on function private.reported_id_guard() from public, anon, authenticated;

drop trigger if exists reviews_reported_id on public.reviews;
create trigger reviews_reported_id before insert on public.reviews
  for each row execute function private.reported_id_guard();

-- -----------------------------------------------------------------------------
-- 4. Moderators: the queue, the decision
-- -----------------------------------------------------------------------------

-- As in 20261213000100_own_reports_closed_and_job_chat_checks.sql, with
-- reviews ("<stars>/5" and the comment; acted on when hidden or removed),
-- and about_id at the end: whom a review is about (null for other kinds).
create or replace view public.moderation_queue with (security_invoker = on) as
select q.target_kind,
       q.target_id,
       q.reporters,
       q.first_reported,
       q.last_reported,
       q.reasons,
       case q.target_kind
         when 'job'     then coalesce((select j.hidden from public.jobs j where j.id = q.target_id),
                                      (q.kept ->> 'hidden')::boolean,
                                      exists (select 1 from private.hidden_jobs h
                                               where h.job_id = q.target_id and h.restored_at is null))
         when 'post'    then coalesce((select p.hidden from public.posts p where p.id = q.target_id),
                                      (q.kept ->> 'hidden')::boolean)
         when 'comment' then coalesce((select c.hidden from public.post_comments c where c.id = q.target_id),
                                      (q.kept ->> 'hidden')::boolean)
         when 'review'  then coalesce((select rv.hidden or rv.deleted from public.reviews rv where rv.id = q.target_id),
                                      (q.kept ->> 'hidden')::boolean or coalesce((q.kept ->> 'deleted')::boolean, false))
         else private.is_restricted(private.reported_account(q.target_kind, q.target_id))
       end as acted_on,
       q.owner as account_id,
       nullif(concat_ws(E'\n\n',
                        case when q.target_kind = 'user'
                             then coalesce((select pr.display_name || coalesce(E'\n' || pr.bio, '')
                                              from public.profiles pr where pr.id = q.target_id),
                                           l.now_text)
                             else l.now_text end,
                        (select string_agg('--- As reported from '
                                             || to_char((v ->> 'first_reported')::timestamptz at time zone 'UTC',
                                                        'YYYY-MM-DD HH24:MI') || E' UTC:\n' || (v ->> 'text'),
                                           E'\n\n' order by (v ->> 'first_reported')::timestamptz)
                           from jsonb_array_elements(vs.versions) v
                          where (v ->> 'text') is distinct from l.now_text)),
              '') as content,
       coalesce(vs.versions, '[]'::jsonb) as reported_versions,
       case when q.target_kind = 'review' then private.review_subject(q.target_id) end as about_id
  from (select r.target_kind,
               r.target_id,
               private.report_target_owner(r.target_kind, r.target_id) as owner,
               count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))::int as reporters,
               min(r.created_at) as first_reported,
               max(r.created_at) as last_reported,
               array_agg(r.reason order by r.created_at) as reasons,
               private.retained_report_target(r.target_kind, r.target_id) as kept
          from public.reports r
         where r.resolution is null and not r.own
         group by r.target_kind, r.target_id) q
  -- The text now: the row's, else a hidden job's kept text, else the copy
  -- kept when the account was deleted.
  cross join lateral (
    select case q.target_kind
             when 'job'     then coalesce((select j.title || E'\n' || j.description from public.jobs j
                                            where j.id = q.target_id),
                                          (select h.title || E'\n' || h.description from private.hidden_jobs h
                                            where h.job_id = q.target_id and h.restored_at is null),
                                          (q.kept ->> 'title') || E'\n' || (q.kept ->> 'description'))
             when 'post'    then coalesce((select p.body from public.posts p where p.id = q.target_id),
                                          q.kept ->> 'body')
             when 'comment' then coalesce((select c.body from public.post_comments c where c.id = q.target_id),
                                          q.kept ->> 'body')
             when 'message' then coalesce((select m.body from public.messages m where m.id = q.target_id),
                                          q.kept ->> 'body')
             when 'review'  then coalesce((select private.review_text(rv.rating, rv.comment)
                                             from public.reviews rv where rv.id = q.target_id),
                                          private.review_text((q.kept ->> 'rating')::int, q.kept ->> 'comment'))
             when 'user'    then case when exists (select 1 from public.profiles pr where pr.id = q.target_id)
                                      then (select pr.bio from public.profiles pr where pr.id = q.target_id)
                                      else q.kept ->> 'bio' end
           end as now_text) l
  -- Every different text the open reports kept, oldest first.
  cross join lateral (
    select jsonb_agg(jsonb_build_object('first_reported', t.first_reported, 'text', t.text)
                     order by t.first_reported) as versions
      from (select private.report_snapshot_text(r.target_kind, s.content) as text,
                   min(r.created_at) as first_reported
              from public.reports r
              join private.report_snapshots s on s.report_id = r.id
             where r.target_kind = q.target_kind and r.target_id = q.target_id
               and r.resolution is null and not r.own
             group by 1) t
     where t.text is not null) vs;

revoke all on public.moderation_queue from public, anon, authenticated;
grant select on public.moderation_queue to service_role;

-- As in 20261212000100_account_deletion_keeps_reports.sql; a review is
-- shown again (restore) or stays hidden (uphold) as a post does. A removed
-- review stays removed.
create or replace function public.moderation_resolve(p_target_kind text, p_target_id uuid, p_decision text,
                                                     p_note text default null)
returns int
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_account   uuid;
  v_n         int;
  v_reporters uuid[];
  v_reporter  uuid;
begin
  if p_decision not in ('restore', 'uphold') then
    raise exception 'decision must be restore or uphold' using errcode = '22023';
  end if;
  if p_target_kind not in ('job', 'post', 'comment', 'user', 'message', 'review') then
    raise exception 'unknown target kind %', p_target_kind using errcode = '22023';
  end if;
  v_account := private.reported_account(p_target_kind, p_target_id);

  if p_target_kind = 'job' then
    update public.jobs set hidden = (p_decision = 'uphold')
     where id = p_target_id and hidden is distinct from (p_decision = 'uphold');
    if p_decision = 'restore' then
      update private.hidden_jobs set restored_at = now() where job_id = p_target_id and restored_at is null;
    end if;
  elsif p_target_kind = 'post' then
    update public.posts set hidden = (p_decision = 'uphold') where id = p_target_id;
  elsif p_target_kind = 'comment' then
    update public.post_comments set hidden = (p_decision = 'uphold') where id = p_target_id;
  elsif p_target_kind = 'review' then
    update public.reviews set hidden = (p_decision = 'uphold')
     where id = p_target_id and hidden is distinct from (p_decision = 'uphold');
  elsif v_account is not null then
    if p_decision = 'uphold' then
      perform private.restrict_account(v_account, 'moderator');
    else
      update private.account_restrictions set lifted_at = now(), note = p_note
       where user_id = v_account and lifted_at is null;
    end if;
  end if;

  -- The open reports about this item: reviewed now, their reporters told.
  with done as (
    update public.reports set resolution = case when p_decision = 'uphold' then 'upheld' else 'dismissed' end,
                              reviewed_at = now()
     where target_kind = p_target_kind and target_id = p_target_id and resolution is null
    returning reporter_id)
  select count(*), coalesce(array_agg(distinct reporter_id) filter (where reporter_id is not null), '{}')
    into v_n, v_reporters from done;

  if p_decision = 'restore' then
    -- Upheld earlier (an appeal): those no longer count either.
    update public.reports set resolution = 'dismissed', reviewed_at = now()
     where target_kind = p_target_kind and target_id = p_target_id and resolution = 'upheld';
    -- Lifting an account's limit clears every report that counted towards it.
    if v_account is not null and p_target_kind in ('user', 'message') then
      update public.reports r set resolution = 'dismissed', reviewed_at = now()
       where r.resolution is distinct from 'dismissed'
         and ((r.target_kind = 'user' and r.target_id = v_account)
           or (r.target_kind = 'message'
               and (exists (select 1 from public.messages m where m.id = r.target_id and m.sender_id = v_account)
                    or private.retained_report_target('message', r.target_id) ->> 'sender_id' = v_account::text)));
    end if;
  end if;

  foreach v_reporter in array v_reporters loop
    perform private.notify(v_reporter, 'report_reviewed', 'Your report was reviewed',
      case when p_decision = 'uphold'
           then 'Thanks for reporting. A Gigvanta moderator agreed and took action.'
           else 'Thanks for reporting. A Gigvanta moderator looked at it and found no rule broken.' end, null);
  end loop;
  return v_n;
end;
$$;

revoke all on function public.moderation_resolve(text, uuid, text, text) from public, anon, authenticated;
grant execute on function public.moderation_resolve(text, uuid, text, text) to service_role;

-- As in 20261214000000_moderators.sql; a review is the caller's own case
-- also when it is about them.
create or replace function public.mod_report_queue()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(q) || jsonb_build_object('own_case', coalesce(q.account_id = v_me, false)
                                                                   or coalesce(q.about_id = v_me, false))
                     order by q.last_reported desc, q.target_kind, q.target_id)
      from (select * from public.moderation_queue mq
             order by mq.last_reported desc, mq.target_kind, mq.target_id
             limit 500) q), '[]'::jsonb);
end;
$$;

-- As in 20261214000000_moderators.sql; takes reviews, and nobody decides a
-- review about them.
create or replace function public.mod_resolve_report(p_target_kind text, p_target_id uuid, p_decision text,
                                                     p_note text default null)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me   uuid := auth.uid();
  v_note text := nullif(btrim(p_note), '');
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_decision is null or p_decision not in ('restore', 'uphold') then
    raise exception 'decision must be restore or uphold' using errcode = '22023';
  end if;
  if p_target_kind is null or p_target_kind not in ('job', 'post', 'comment', 'user', 'message', 'review') then
    raise exception 'unknown target kind %', p_target_kind using errcode = '22023';
  end if;
  if p_target_id is null then
    raise exception 'target is missing' using errcode = '22023';
  end if;
  if v_note is not null and char_length(v_note) > 2000 then
    raise exception 'the note is too long' using errcode = '22001';
  end if;
  if private.report_target_owner(p_target_kind, p_target_id) = v_me
     or private.reported_account(p_target_kind, p_target_id) = v_me
     or (p_target_kind = 'review' and private.review_subject(p_target_id) = v_me) then
    raise exception 'moderators can''t decide reports about their own content or account'
      using errcode = '42501', hint = 'own_case';
  end if;

  perform public.moderation_resolve(p_target_kind, p_target_id, p_decision, v_note);

  insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision, note)
  values (v_me, 'report', p_target_kind, p_target_id, p_decision, v_note);
end;
$$;

revoke all on function public.mod_report_queue(), public.mod_resolve_report(text, uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.mod_report_queue(), public.mod_resolve_report(text, uuid, text, text)
  to authenticated;

-- -----------------------------------------------------------------------------
-- 5. An admin removes a review
-- -----------------------------------------------------------------------------

-- Like admin_delete_post (20261223000000_admin_followups.sql): for good, the
-- reviewer told with the start of the comment (or its stars), the log row
-- naming it. The row stays, read by nobody but its reviewer, and the open
-- reports keep their copy for the moderators. Nobody removes a review they
-- wrote or one about them this way.
create or replace function public.admin_delete_review(p_review uuid, p_reason text default null)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_reason text := private.admin_reason(p_reason);
  v_review public.reviews;
  v_text   text;
begin
  select * into v_review from public.reviews rv where rv.id = p_review for update;
  if not found or v_review.deleted then
    raise exception 'there is no such review' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_me in (v_review.reviewer_id, v_review.target_id) then
    raise exception 'admins can''t remove their own reviews or reviews about them' using errcode = '42501',
      hint = 'own_case';
  end if;
  v_text := coalesce(nullif(private.admin_excerpt(v_review.comment), ''), v_review.rating::text || '/5');
  update public.reviews rv set deleted = true where rv.id = p_review;
  perform private.notify(v_review.reviewer_id, 'moderation', 'Review removed by a moderator',
                         format('A Gigvanta moderator removed your review "%s".', v_text)
                           || private.admin_reason_text(v_reason),
                         null);
  perform private.admin_log(v_me, 'review', p_review, 'delete', v_reason, jsonb_build_object('excerpt', v_text));
end;
$$;

revoke all on function public.admin_delete_review(uuid, text) from public, anon, authenticated;
grant execute on function public.admin_delete_review(uuid, text) to authenticated;

-- -----------------------------------------------------------------------------
-- 6. Applications: who moves them, and when
-- -----------------------------------------------------------------------------

-- As in 20261204000000_qa_fixes.sql; work under way (in_progress) can be
-- cancelled by either side.
--   worker:   pending | accepted -> withdrawn; withdrawn -> pending (job open);
--             in_progress -> cancelled
--   employer: pending -> accepted | in_progress | completed | rejected,
--             accepted -> in_progress | completed | rejected,
--             in_progress -> completed | cancelled
create or replace function private.applications_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_is_employer boolean;
  v_reopening boolean := false;
begin
  if current_user not in ('anon', 'authenticated') then return new; end if;

  if tg_op = 'INSERT' then
    if new.status <> 'pending' then
      raise exception 'new applications must be pending' using errcode = '42501';
    end if;
    if new.hours is not null then
      raise exception 'hours are set when the job is completed' using errcode = '42501';
    end if;
    return new;
  end if;

  if new.job_id is distinct from old.job_id or new.worker_id is distinct from old.worker_id then
    raise exception 'applications.job_id/worker_id cannot change' using errcode = '42501';
  end if;
  v_is_employer := private.is_job_employer(old.job_id);

  if new.status is distinct from old.status then
    if v_uid = old.worker_id then
      v_reopening := old.status = 'withdrawn' and new.status = 'pending';
      if v_reopening and not private.job_open_for_viewer(old.job_id) then
        raise exception 'this job is no longer accepting applications' using errcode = '42501';
      end if;
      if not (v_reopening
              or (new.status = 'withdrawn' and old.status in ('pending', 'accepted'))
              or (new.status = 'cancelled' and old.status = 'in_progress')) then
        raise exception 'workers can only withdraw a pending or accepted application, apply again after withdrawing, '
                        'or cancel work under way'
          using errcode = '42501';
      end if;
    elsif v_is_employer then
      if not ((old.status = 'pending'     and new.status in ('accepted', 'in_progress', 'completed', 'rejected'))
           or (old.status = 'accepted'    and new.status in ('in_progress', 'completed', 'rejected'))
           or (old.status = 'in_progress' and new.status in ('completed', 'cancelled'))) then
        raise exception 'employer cannot change status from % to %', old.status, new.status using errcode = '42501';
      end if;
    else
      raise exception 'not allowed' using errcode = '42501';
    end if;
  end if;

  -- Hours worked (hourly jobs) are set by the employer when confirming
  -- completion, and never changed afterwards (see section 5).
  if new.hours is distinct from old.hours
     and not (v_is_employer and new.status = 'completed' and old.status <> 'completed') then
    raise exception 'hours can only be set by the employer when confirming completion' using errcode = '42501';
  end if;

  if new.cover_message is distinct from old.cover_message
     and not (v_uid = old.worker_id and (old.status = 'pending' or v_reopening)) then
    raise exception 'cover_message can only be edited by the worker while pending' using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke all on function private.applications_guard() from public, anon, authenticated;

-- A cancel reason as stored: spaces and line breaks folded, null when
-- empty, at most 150 characters (so the notice with the job's title and a
-- name always fits).
create or replace function private.work_cancel_reason(p_reason text)
returns text
language plpgsql immutable
set search_path = ''
as $$
declare
  v text := nullif(btrim(regexp_replace(coalesce(p_reason, ''), '\s+', ' ', 'g')), '');
begin
  if char_length(v) > 150 then
    raise exception 'the reason is too long (at most 150 characters)' using errcode = '22001', hint = 'reason_long';
  end if;
  return v;
end;
$$;

revoke all on function private.work_cancel_reason(text) from public, anon, authenticated;

-- BEFORE INSERT OR UPDATE, from clients (after applications_guard, which
-- checks who may make each move): who cancelled is the server's, the
-- reason is written only with the cancel and only where the one cancelling
-- may write to the other side, and work starts and is completed no earlier
-- than the job's first day.
create or replace function private.applications_guard_work()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_start date;
  v_me    uuid := auth.uid();
  v_other uuid;
begin
  if not private.from_client() then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.cancel_reason := null;
    new.cancelled_by := null;
    return new;
  end if;

  if new.status = 'cancelled' and old.status is distinct from 'cancelled' then
    new.cancelled_by := case when v_me = old.worker_id then 'worker' else 'employer' end;
    new.cancel_reason := private.work_cancel_reason(new.cancel_reason);
    if new.cancel_reason is not null then
      -- The reason reaches the other side as written: no way around a
      -- block, or around the rules on adults writing to people under 18.
      v_other := case when v_me = old.worker_id
                      then (select j.employer_id from public.jobs j where j.id = old.job_id)
                      else old.worker_id end;
      if exists (select 1 from public.blocked_users b
                  where not b.deleted
                    and ((b.blocker_id = v_me and b.blocked_id = v_other)
                      or (b.blocker_id = v_other and b.blocked_id = v_me)))
         or private.contact_refusal(v_me, v_other, false) is not null then
        raise exception using errcode = '42501', hint = 'reason_refused',
          message = 'You can''t write to this person, so the work can only be cancelled without a reason.';
      end if;
    end if;
  else
    new.cancelled_by := old.cancelled_by;
    if new.cancel_reason is distinct from old.cancel_reason then
      raise exception 'a reason is given only when cancelling the work' using errcode = '42501';
    end if;
  end if;

  if new.status is distinct from old.status and new.status in ('in_progress', 'completed') then
    select j.start_date into v_start from public.jobs j where j.id = new.job_id;
    if v_start is not null and v_start > private.prague_today() then
      raise exception using errcode = '42501', hint = 'before_start',
        message = format('This job starts on %s. The work can be started or marked completed from that day.',
                         to_char(v_start, 'YYYY-MM-DD'));
    end if;
  end if;
  return new;
end;
$$;

revoke all on function private.applications_guard_work() from public, anon, authenticated;

drop trigger if exists applications_guard_work on public.applications;
create trigger applications_guard_work before insert or update on public.applications
  for each row execute function private.applications_guard_work();

-- As in 20261210000001_notification_actor.sql; cancelled work tells the
-- other side, with the reason when one was given.
create or replace function private.applications_after()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_job    public.jobs%rowtype;
  v_worker text;
begin
  select * into v_job from public.jobs where id = new.job_id;
  select display_name into v_worker from public.profiles where id = new.worker_id;

  if tg_op = 'INSERT' then
    perform private.notify(v_job.employer_id, 'application', 'New application',
                           format('%s applied to "%s"', v_worker, v_job.title), new.job_id, new.worker_id);
    return null;
  end if;

  if new.status is distinct from old.status then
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
                             format('The employer cancelled your place on %s.', v_job.title), new.job_id);
    elsif new.status = 'cancelled' and new.cancelled_by = 'worker' then
      perform private.notify(v_job.employer_id, 'application_withdrawn', 'Work cancelled',
                             format('%s cancelled the work on "%s".', v_worker, v_job.title)
                               || coalesce(' Reason: ' || new.cancel_reason, ''),
                             new.job_id, new.worker_id);
    elsif new.status = 'cancelled' then
      perform private.notify(new.worker_id, 'application_status', 'Place cancelled',
                             format('The employer cancelled the work on "%s".', v_job.title)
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
                             format('"%s": %s', v_job.title, replace(new.status, '_', ' ')), new.job_id);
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

-- -----------------------------------------------------------------------------
-- 7. A name in "Work cancelled" follows the person, as in "withdrew from"
-- -----------------------------------------------------------------------------

-- As in 20261211010000_notification_names.sql, with "<name> cancelled the
-- work on".
create or replace function private.notification_names_as(p_kind text, p_title text, p_body text, p_name text)
returns boolean
language sql immutable
set search_path = pg_catalog, pg_temp
as $$
  select coalesce(p_name, '') <> '' and coalesce(case p_kind
    when 'message' then p_title = left('New message from ' || p_name, 200)
    when 'application' then starts_with(p_body, p_name || ' applied to "')
                         or starts_with(p_body, p_name || ' applied again to "')
    when 'application_withdrawn' then starts_with(p_body, p_name || ' withdrew from "')
                                   or starts_with(p_body, p_name || ' cancelled the work on "')
    when 'review' then starts_with(p_body, p_name || ' rated you ')
    when 'comment' then starts_with(p_body, p_name || ': ')
  end, false);
$$;

revoke all on function private.notification_names_as(text, text, text, text) from public, anon, authenticated;

-- As in 20261211010000_notification_names.sql, with "<name> cancelled the
-- work on".
create or replace function private.notification_name_slot(p_kind text, p_title text, p_body text, p_link uuid,
                                                          p_actor uuid, p_names text[])
returns text
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v text;
  m text[];
begin
  foreach v in array coalesce((select array_agg(x order by o) from unnest(p_names) with ordinality u(x, o)
                                where x is not null), '{}') loop
    if private.notification_names_as(p_kind, p_title, p_body, v) then
      return v;
    end if;
  end loop;
  if p_kind = 'message' then
    if starts_with(p_title, 'New message from ') then
      return substr(p_title, char_length('New message from ') + 1);
    end if;
    return null;
  end if;
  if p_kind = 'comment' then
    select left(p_body, char_length(p_body) - char_length(x.s)) into v
      from public.post_comments pc
      cross join lateral (values (': ' || private.elide(pc.body, 80)), (': ' || left(pc.body, 80))) x(s)
     where pc.post_id = p_link and pc.author_id = p_actor
       and char_length(p_body) > char_length(x.s) and right(p_body, char_length(x.s)) = x.s
     order by char_length(x.s) desc
     limit 1;
    return v;
  end if;
  m := case
         when p_kind in ('application', 'application_withdrawn')
           then regexp_match(p_body, '^(.+?) (?:applied to|applied again to|withdrew from|cancelled the work on) "')
         when p_kind = 'review'
           then regexp_match(p_body, '^(.+?) rated you [0-9]+/5 for "')
       end;
  return m[1];
end;
$$;

revoke all on function private.notification_name_slot(text, text, text, uuid, uuid, text[])
  from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 8. The data download leaves out hidden and removed reviews about the person
-- -----------------------------------------------------------------------------

-- As in 20261217000400_saved_searches.sql; reviews_received holds only the
-- reviews shown (the person a hidden or removed review is about can't read
-- it anywhere else either). reviews_written still has the person's own.
create or replace function public.export_my_data()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'format', 'gigvanta-export-1',
    'exported_at', now(),
    'account', (select jsonb_build_object('id', u.id, 'email', u.email, 'new_email', nullif(u.email_change, ''),
                                          'created_at', u.created_at, 'last_sign_in_at', u.last_sign_in_at)
                  from auth.users u where u.id = v_uid),
    'profile', (select to_jsonb(p) from public.profiles p where p.id = v_uid),
    'private_details', (select to_jsonb(d) from public.private_details d where d.user_id = v_uid),
    'jobs', coalesce((select jsonb_agg(to_jsonb(j) order by j.created_at)
                        from public.jobs j where j.employer_id = v_uid), '[]'),
    'applications', coalesce((select jsonb_agg(to_jsonb(a) order by a.created_at)
                                from public.applications a where a.worker_id = v_uid), '[]'),
    'conversations', coalesce((select jsonb_agg(to_jsonb(c) order by c.created_at)
                                 from public.conversations c where v_uid in (c.user_a, c.user_b)), '[]'),
    'messages', coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at)
                            from public.messages m
                            join public.conversations c on c.id = m.conversation_id
                           where v_uid in (c.user_a, c.user_b)), '[]'),
    'reviews_written', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                   from public.reviews r where r.reviewer_id = v_uid), '[]'),
    -- Not the ones hidden after reports or removed by a moderator.
    'reviews_received', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                    from public.reviews r
                                   where r.target_id = v_uid and not r.hidden and not r.deleted), '[]'),
    'transactions', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at)
                                from public.transactions t
                                join public.applications a on a.id = t.application_id
                                join public.jobs j on j.id = a.job_id
                               where v_uid in (a.worker_id, j.employer_id)), '[]'),
    'saved_jobs', coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at)
                              from public.saved_jobs s where s.user_id = v_uid), '[]'),
    'blocked_users', coalesce((select jsonb_agg(to_jsonb(b) order by b.created_at)
                                 from public.blocked_users b where b.blocker_id = v_uid), '[]'),
    'reports', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                           from public.reports r where r.reporter_id = v_uid), '[]'),
    'posts', coalesce((select jsonb_agg(to_jsonb(p) order by p.created_at)
                         from public.posts p where p.author_id = v_uid), '[]'),
    'post_comments', coalesce((select jsonb_agg(to_jsonb(c) order by c.created_at)
                                 from public.post_comments c where c.author_id = v_uid), '[]'),
    'post_likes', coalesce((select jsonb_agg(to_jsonb(l) order by l.created_at)
                              from public.post_likes l where l.user_id = v_uid), '[]'),
    'notifications', coalesce((select jsonb_agg(to_jsonb(n) order by n.created_at)
                                 from public.notifications n where n.user_id = v_uid), '[]'),
    -- The deciding moderator stays private, as on the row itself.
    'verification', (select to_jsonb(v) - 'decided_by'
                       from public.employer_verifications v where v.user_id = v_uid),
    -- No row means every group is on.
    'email_settings', coalesce((select jsonb_build_object('applications', s.applications, 'messages', s.messages,
                                                          'account', s.account, 'updated_at', s.updated_at)
                                  from public.email_settings s where s.user_id = v_uid),
                               jsonb_build_object('applications', 'on', 'messages', 'on',
                                                  'account', 'on', 'updated_at', null)),
    -- What is kept about each email: never its address, subject or content.
    'emails', coalesce((select jsonb_agg(jsonb_build_object('group', e.grp, 'item_count', e.item_count,
                                                            'state', e.state, 'created_at', e.created_at,
                                                            'sent_at', e.sent_at)
                                         order by e.created_at)
                          from private.emails e where e.user_id = v_uid), '[]'),
    'saved_searches', coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at, s.id)
                                  from public.saved_searches s where s.user_id = v_uid), '[]'));
end;
$$;

revoke all on function public.export_my_data() from public, anon, authenticated;
grant execute on function public.export_my_data() to authenticated;

notify pgrst, 'reload schema';
