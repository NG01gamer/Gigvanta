-- Review of new employers' first listings
--
-- A job from an employer who has no approved listing yet is held for review:
-- only the employer sees it (My jobs, the job page, the desktop app) until a
-- moderator approves it. Moderators find it in Moderation, New listings
-- (rpc/mod_listing_queue), with the employer's account age and verification,
-- and approve or decline it with a reason (rpc/mod_decide_listing, kept in
-- private.job_reviews and shown in the moderators' log, rpc/mod_log, as
-- action `listing`). The employer gets a notice either
-- way, and an email in the account group that never names the job or the
-- reason. Once an employer has an approved listing, the next ones go live at
-- once.
--
--   jobs.review_state   'approved' (the default: every job before this
--                       migration, and jobs the service role writes),
--                       'pending' or 'declined'. `status` keeps its values,
--                       so the released apps (1.2, 1.3) keep working: their
--                       employer sees a held job as open, nobody else sees
--                       it at all.
--   jobs.review_reason  why a moderator declined it (only the owner ever
--                       reads a declined job).
--   jobs.listed_at      when an approved job went live, if later than
--                       created_at (a moderator's approval, a draft
--                       published; null otherwise). Saved-search alerts
--                       count a job as new from coalesce(listed_at,
--                       created_at), so a job approved after an alert's
--                       cutoff is still alerted. public_jobs keeps its
--                       columns (a new one would stop the older files that
--                       define it from running again).
--
-- How many approved listings an employer needs before the next goes live at
-- once is private.listing_rules.trusted_after (20261229000000_listing_quality.sql;
-- default 1; 0 turns the review off). Admins are trusted. An employer who
-- already had a job before this migration has an approved one, so is trusted.
--
-- The employer can't set the three columns (jobs_review_hold keeps them for
-- the anon and authenticated roles). A declined job whose title,
-- description, schedule or pay the employer changes goes back to the queue.
-- An approved job never goes back to review.
--
-- Every path that shows a job to someone else asks for review_state =
-- 'approved': both SELECT policies on jobs, public_jobs,
-- private.job_open_for_viewer (applying, and a withdrawn application taken
-- back) and private.jobs_visible_to (saved-search alerts and the digest).
-- Moderators read held jobs only through the queue, never through the
-- table, so their own job lists (and desktop app) stay as everyone's.
--
-- Redefined from their newest bodies: policies jobs_select_anon
-- (20261203000000_content_moderation.sql) and jobs_select_auth
-- (20261202000000_microwork.sql), private.job_open_for_viewer
-- (20261202000000_microwork.sql), public.public_jobs (only its filter;
-- 20261228000600_abuse_followups.sql), private.jobs_visible_to and
-- private.saved_search_digest (20261217000500_search_alerts.sql; a job is
-- new from listed_at in both), and private.email_group,
-- private.email_link, private.email_texts and private.email_compose
-- (20261224000000_moderation_emails.sql), and public.mod_log
-- (20261228000600_abuse_followups.sql), which now also lists the listing
-- decisions (not those about the moderator's own jobs). moderation_log's action check stays as it is: a new value in it
-- would stop 20261222000000_admins.sql from running again on a stack that
-- has such rows; private.job_reviews takes its ids from moderation_log's
-- sequence instead, so the log keeps one order.
--
-- Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Columns, the decisions table
-- -----------------------------------------------------------------------------

alter table public.jobs add column if not exists review_state text not null default 'approved';
alter table public.jobs add column if not exists review_reason text;
alter table public.jobs add column if not exists listed_at timestamptz;

alter table public.jobs drop constraint if exists jobs_review_state_check;
alter table public.jobs add constraint jobs_review_state_check
  check (review_state in ('pending', 'approved', 'declined'));
alter table public.jobs drop constraint if exists jobs_review_reason_check;
alter table public.jobs add constraint jobs_review_reason_check
  check (char_length(review_reason) <= 500);

create index if not exists jobs_review_pending_idx on public.jobs (created_at) where review_state = 'pending';

-- Signed-out visitors read jobs column by column (public_jobs is
-- security_invoker, and the policy reads review_state); every column is
-- granted, so `select=*` keeps working. They only ever read approved jobs,
-- whose review_reason is null.
grant select (review_state, review_reason, listed_at) on public.jobs to anon;

-- Who decided, kept away from the employer (as employer_verifications keeps
-- decided_by), and the job's title then, for the log. One row per decision;
-- no foreign keys, so it outlives the job and the moderator's account (not
-- the employer's: 20261229000600 deletes their rows with their account). The
-- id comes from moderation_log's sequence: rpc/mod_log lists both in one
-- order.
create table if not exists private.job_reviews (
  id         bigint primary key default nextval('public.moderation_log_id_seq'::regclass),
  job_id     uuid not null,
  decided_by uuid not null,
  decided_at timestamptz not null default now(),
  decision   text not null check (decision in ('approve', 'decline')),
  reason     text check (char_length(reason) <= 500),
  title      text,
  -- The job's employer, so the rows go when their account is deleted
  -- (private.account_delete_reviews_and_support, 20261229000600).
  employer_id uuid
);

alter table private.job_reviews add column if not exists employer_id uuid;
update private.job_reviews r set employer_id = j.employer_id
  from public.jobs j where j.id = r.job_id and r.employer_id is null;

create index if not exists job_reviews_job_idx on private.job_reviews (job_id);
create index if not exists job_reviews_employer_idx on private.job_reviews (employer_id);

alter table private.job_reviews enable row level security;
revoke all on table private.job_reviews from public, anon, authenticated;


-- -----------------------------------------------------------------------------
-- 2. Who is trusted, and the hold
-- -----------------------------------------------------------------------------

-- An employer whose next listing goes live at once: the review is off
-- (trusted_after 0), an admin, or at least trusted_after approved listings
-- that aren't hidden.
create or replace function private.employer_trusted(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce((select r.trusted_after from private.listing_rules r where r.id), 1) = 0
      or private.is_admin(p)
      or (select count(*) from public.jobs j
           where j.employer_id = p and j.review_state = 'approved' and not j.hidden)
         >= coalesce((select r.trusted_after from private.listing_rules r where r.id), 1);
$$;

-- Not security definer: current_user is the caller's role (as in
-- jobs_guard), and the definer's inside rpc/mod_decide_listing and the
-- admins' functions, which may set the columns.
create or replace function private.jobs_review_hold()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('anon', 'authenticated') then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.review_state := case when private.employer_trusted(new.employer_id) then 'approved' else 'pending' end;
    new.review_reason := null;
    new.listed_at := null;
    return new;
  end if;

  new.review_state := old.review_state;
  new.review_reason := old.review_reason;
  new.listed_at := old.listed_at;
  -- Declined, then changed: back to the queue.
  if old.review_state = 'declined'
     and (new.title, new.description, new.duration, new.payment, new.payment_type, new.schedule_kind,
          new.start_date, new.end_date, new.weekdays, new.start_time, new.end_time)
         is distinct from
         (old.title, old.description, old.duration, old.payment, old.payment_type, old.schedule_kind,
          old.start_date, old.end_date, old.weekdays, old.start_time, old.end_time) then
    new.review_state := 'pending';
    new.review_reason := null;
  end if;
  -- An approved draft published: it goes live now.
  if new.review_state = 'approved' and old.status = 'draft' and new.status = 'open' and new.listed_at is null then
    new.listed_at := now();
  end if;
  return new;
end;
$$;

drop trigger if exists jobs_review_hold on public.jobs;
create trigger jobs_review_hold before insert or update on public.jobs
  for each row execute function private.jobs_review_hold();

-- -----------------------------------------------------------------------------
-- 3. Nobody else sees a held job
-- -----------------------------------------------------------------------------

-- As in 20261203000000_content_moderation.sql, approved only.
drop policy if exists jobs_select_anon on public.jobs;
create policy jobs_select_anon on public.jobs
  for select to anon
  using (status = 'open' and not hidden and review_state = 'approved'
         and exists (select 1 from public.profiles pr where pr.id = employer_id and not pr.private_profile));

-- As in 20261202000000_microwork.sql; someone else's open job only when
-- approved (a held job has no applications, so has_applied never shows one).
drop policy if exists jobs_select_auth on public.jobs;
create policy jobs_select_auth on public.jobs
  for select to authenticated using (
    employer_id = (select auth.uid())
    or (not public.is_blocked((select auth.uid()), employer_id)
        and ((status = 'open' and not hidden and review_state = 'approved'
              and min_age <= (select public.viewer_max_age()))
             or private.has_applied(id))));

-- As in 20261202000000_microwork.sql, approved only: nobody applies to a
-- held job, and a withdrawn application isn't taken back on one.
create or replace function private.job_open_for_viewer(p_job uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.jobs j
     where j.id = p_job
       and j.status = 'open'
       and not j.hidden
       and j.review_state = 'approved'
       and j.min_age <= public.viewer_max_age()
       and j.employer_id <> auth.uid()
       and not public.is_blocked(auth.uid(), j.employer_id));
$$;

-- As in 20261228000600_abuse_followups.sql (the employer's rating from
-- private.review_stats), approved only (the same columns), and its
-- created_at is when the job went live (coalesce(listed_at, created_at):
-- a moderator's approval, an approved draft published), so a listing
-- approved after a wait is dated and sorted (the website's
-- order=created_at.desc) from then, not from when it was written. A new
-- column would stop the older files that define the view from running
-- again.
create or replace view public.public_jobs with (security_invoker = on) as
select j.id,
       j.employer_id,
       p.display_name                  as employer_name,
       p.avatar_color                  as employer_avatar_color,
       r.avg_rating                    as employer_rating,
       coalesce(r.review_count, 0)     as employer_review_count,
       j.title, j.description, j.category, j.location,
       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.min_age,
       coalesce(j.listed_at, j.created_at) as created_at, j.updated_at,
       j.duration_kind, j.experience_level,
       p.verification                  as employer_verification,
       p.verified_company_name         as employer_company_name,
       j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time, j.end_time
  from public.jobs j
  join public.profiles p on p.id = j.employer_id
  left join lateral private.review_stats(j.employer_id) r on true
 where j.status = 'open' and not j.hidden and j.review_state = 'approved';

grant select on public.public_jobs to anon, authenticated;

-- As in 20261217000500_search_alerts.sql, approved only, and new from when
-- the job went live (listed_at), so a job approved after a cutoff is still
-- alerted once.
create or replace function private.jobs_visible_to(p_user uuid, p_after timestamptz, p_upto timestamptz)
returns setof public.jobs
language sql stable security definer
set search_path = ''
as $$
  select j.*
    from public.jobs j
   where j.status = 'open'
     and not j.hidden
     and j.review_state = 'approved'
     and coalesce(j.listed_at, j.created_at) > p_after
     and coalesce(j.listed_at, j.created_at) <= p_upto
     and coalesce(j.min_age, 15) <= (select private.worker_max_age(p_user))
     and j.employer_id is distinct from p_user
     and not exists (select 1 from public.blocked_users b
                      where not b.deleted
                        and ((b.blocker_id = p_user and b.blocked_id = j.employer_id)
                             or (b.blocker_id = j.employer_id and b.blocked_id = p_user)))
     and not coalesce(j.category = any ((select d.hidden_categories from public.private_details d
                                          where d.user_id = p_user)::text[]), false)
     and not exists (select 1 from public.reports r
                      where r.reporter_id = p_user and r.target_kind = 'job' and r.target_id = j.id);
$$;

-- As in 20261217000500_search_alerts.sql; new from listed_at: each search
-- keeps a job that went live (listed_at, as jobs_visible_to reads it)
-- after the search's last alert, also when it was posted before it and
-- held for review, and lists them newest first by that time.
create or replace function private.saved_search_digest(p_now timestamptz default now(), p_users uuid[] default null)
returns table (user_id uuid, search_id uuid, job_ids uuid[], cutoff timestamptz)
language sql stable
set search_path = ''
as $$
  with s as materialized (
    select s.id, s.user_id, s.filters, s.created_at,
           greatest(coalesce(s.last_alert_at, s.created_at),
                    (select c.sending_since from private.email_config c where c.id)) as since,
           private.filter_category(s.filters ->> 'cat') as category,
           private.filter_area(s.filters ->> 'loc') as area,
           private.filter_words(s.filters) as words
      from public.saved_searches s
     where s.alert = 'daily'
       and s.last_seen_at > p_now - interval '90 days'
       and (p_users is null or s.user_id = any (p_users))
  ), u as materialized (
    select g.user_id, g.since,
           private.worker_max_age(g.user_id) < 18 or private.may_be_minor(g.user_id) as minor,
           (select jsonb_build_object('availability', to_jsonb(d.availability), 'skills', coalesce(pr.skills, ''))
              from public.profiles pr
              left join public.private_details d on d.user_id = pr.id
             where pr.id = g.user_id) as me,
           array(select distinct x.j
                   from private.emails e
                   join private.email_alert_items i on i.email_id = e.id
                  cross join unnest(i.job_ids) x(j)
                  where e.user_id = g.user_id and e.grp = 'alerts' and e.state = 'sent'
                    and i.cutoff > g.since) as mailed
      from (select s.user_id, min(s.since) as since from s group by s.user_id) g
  ), c as materialized (
    select u.user_id, j.id, coalesce(j.listed_at, j.created_at) as new_at, j.category, j.location, x.doc, private.filter_text(x.doc) as hay
      from u
     cross join lateral private.jobs_visible_to(u.user_id, u.since, p_now - interval '3 hours') j
      join public.profiles p on p.id = j.employer_id
     cross join lateral (select to_jsonb(j) || jsonb_build_object('employer_name', p.display_name) as doc) x
     where j.id <> all (u.mailed)
       and not (u.minor and exists (select 1 from public.reports r
                                     where r.target_kind = 'job' and r.target_id = j.id and r.resolution is null))
  ), t as (
    select private.prague_today(p_now) as today
  )
  select s.user_id, s.id, array_agg(c.id order by c.new_at desc, c.id desc), p_now - interval '3 hours'
    from s
    join u on u.user_id = s.user_id
    join c on c.user_id = s.user_id and c.new_at > s.since
   cross join t
   where (s.category is null or c.category = s.category)
     and (s.area is null or c.location = any (s.area))
     and not exists (select 1 from unnest(s.words) w where strpos(c.hay, w) = 0)
     and private.job_matches(s.filters, c.doc, u.me, t.today)
   group by s.user_id, s.id;
$$;

-- -----------------------------------------------------------------------------
-- 4. The moderators' queue and decision
-- -----------------------------------------------------------------------------

-- Held open jobs, oldest first (200 at most), without the moderator's own.
create or replace function public.mod_listing_queue()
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
    select jsonb_agg(jsonb_build_object(
             'id', j.id, 'title', j.title, 'description', j.description, 'category', j.category,
             'location', j.location, 'payment_type', j.payment_type, 'payment', j.payment,
             'duration', j.duration, 'duration_kind', j.duration_kind, 'remote', j.remote,
             'skills', j.skills, 'min_age', j.min_age, 'experience_level', j.experience_level,
             'schedule_kind', j.schedule_kind, 'start_date', j.start_date, 'end_date', j.end_date,
             'weekdays', j.weekdays, 'start_time', j.start_time, 'end_time', j.end_time,
             'created_at', j.created_at, 'updated_at', j.updated_at,
             'resubmitted', exists (select 1 from private.job_reviews x where x.job_id = j.id),
             'employer_id', j.employer_id, 'employer_name', p.display_name,
             'employer_created_at', coalesce(u.created_at, p.created_at),
             'employer_verification', p.verification,
             'verification_state', v.state, 'verification_kind', v.kind,
             'company_name', v.company_name, 'ico', v.ico, 'full_name', d.full_name,
             'other_jobs', (select count(*) from public.jobs o where o.employer_id = j.employer_id and o.id <> j.id),
             'suspended', private.is_suspended(j.employer_id),
             'restricted', private.is_restricted(j.employer_id))
           order by j.created_at, j.id)
      from (select * from public.jobs x
             where x.review_state = 'pending' and x.status = 'open' and x.employer_id <> v_me
             order by x.created_at, x.id
             limit 200) j
      join public.profiles p on p.id = j.employer_id
      left join auth.users u on u.id = j.employer_id
      left join public.employer_verifications v on v.user_id = j.employer_id
      left join public.private_details d on d.user_id = j.employer_id),
    '[]'::jsonb);
end;
$$;

-- p_decision 'approve' or 'decline'; a decline needs a reason (at most 500
-- characters), which the employer reads in My jobs and in the notice.
create or replace function public.mod_decide_listing(p_job uuid, p_decision text, p_reason text default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_job    public.jobs%rowtype;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_decision is null or p_decision not in ('approve', 'decline') then
    raise exception 'the decision is approve or decline' using errcode = '22023', hint = 'bad_decision';
  end if;
  if p_decision = 'decline' and (v_reason is null or char_length(v_reason) > 500) then
    raise exception 'say why the listing is declined, in at most 500 characters'
      using errcode = '22023', hint = 'reason_needed';
  end if;
  if v_reason is not null and char_length(v_reason) > 500 then
    raise exception 'the note is at most 500 characters' using errcode = '22023', hint = 'reason_needed';
  end if;

  select * into v_job from public.jobs j where j.id = p_job for update;
  if not found or v_job.review_state <> 'pending' then
    raise exception 'this listing isn''t waiting for review' using errcode = '22023', hint = 'not_pending';
  end if;
  if v_job.employer_id = v_me then
    raise exception 'a moderator doesn''t review their own listing' using errcode = '42501', hint = 'own_case';
  end if;

  if p_decision = 'approve' then
    update public.jobs j
       set review_state = 'approved', review_reason = null, listed_at = now()
     where j.id = p_job;
  else
    update public.jobs j
       set review_state = 'declined', review_reason = v_reason
     where j.id = p_job;
  end if;

  insert into private.job_reviews (job_id, decided_by, decision, reason, title)
  values (p_job, v_me, p_decision, v_reason, v_job.title);

  -- No job title in the notice: the reason (declined) is the body.
  if p_decision = 'approve' then
    perform private.notify(v_job.employer_id, 'listing_review', 'Listing approved',
                           'A Gigvanta moderator approved your job. It is now visible on Gigvanta.', p_job);
  else
    perform private.notify(v_job.employer_id, 'listing_review', 'Listing not approved', v_reason, p_job);
  end if;

  return jsonb_build_object('id', p_job, 'review_state',
                            case when p_decision = 'approve' then 'approved' else 'declined' end);
end;
$$;

-- As in 20261228000600_abuse_followups.sql (a moderator's log leaves out the
-- rows about them; an admin's keeps every row), with the listing decisions
-- (private.job_reviews) as rows of action `listing`, target_kind `job`,
-- decision `approve` | `decline`, the reason as the note and the job's title
-- then in details ({"title": ...}), newest first by id with the others; a
-- decision about the moderator's own job is left out too.
create or replace function public.mod_log(p_limit int default 50)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me    uuid := auth.uid();
  v_n     int := greatest(1, least(coalesce(p_limit, 50), 200));
  v_admin boolean;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  v_admin := private.is_admin(v_me);
  return coalesce((
    select jsonb_agg(to_jsonb(l) || jsonb_build_object('moderator_name', p.display_name) order by l.id desc)
      from (select * from (
              (select ml.id, ml.moderator_id, ml.action, ml.target_kind, ml.target_id, ml.decision, ml.note,
                      ml.created_at, ml.details
                 from public.moderation_log ml
                where v_admin or not private.log_row_about(ml.target_kind, ml.target_id, v_me)
                order by ml.id desc
                limit v_n)
              union all
              (select r.id, r.decided_by, 'listing', 'job', r.job_id, r.decision, r.reason, r.decided_at,
                      jsonb_build_object('title', r.title)
                 from private.job_reviews r
                where v_admin
                   or not exists (select 1 from public.jobs j where j.id = r.job_id and j.employer_id = v_me)
                order by r.id desc
                limit v_n)) u
             order by u.id desc
             limit v_n) l
      left join public.profiles p on p.id = l.moderator_id), '[]'::jsonb);
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Grants
-- -----------------------------------------------------------------------------

revoke all on function private.employer_trusted(uuid) from public, anon, authenticated;
revoke all on function private.jobs_review_hold() from public, anon, authenticated;
revoke all on function private.jobs_visible_to(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function private.saved_search_digest(timestamptz, uuid[]) from public, anon, authenticated;
revoke all on function public.mod_listing_queue() from public, anon, authenticated;
revoke all on function public.mod_decide_listing(uuid, text, text) from public, anon, authenticated;
grant execute on function public.mod_listing_queue() to authenticated;
grant execute on function public.mod_decide_listing(uuid, text, text) to authenticated;
revoke all on function public.mod_log(int) from public, anon, authenticated;
grant execute on function public.mod_log(int) to authenticated;

-- The trigger runs as the employer's role (as jobs_text_quality) and asks
-- the definer function.
grant execute on function private.employer_trusted(uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 6. The emails: "Listing approved" and "Listing not approved"
-- -----------------------------------------------------------------------------

-- In the account group, linked to the job in My jobs. The line names
-- neither the job nor the reason, so the email is the same for everyone.

-- As in 20261224000000_moderation_emails.sql, with "Listing approved" and
-- "Listing not approved" (kind listing_review) in the account group.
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
    when p_kind = 'listing_review' and p_title in ('Listing approved', 'Listing not approved') then 'account'
  end;
$$;

revoke all on function private.email_group(text, text) from public, anon, authenticated;

-- As in 20261224000000_moderation_emails.sql; a listing decision links to
-- the job in My jobs.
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
    when p_kind = 'listing_review' then '#/my-jobs' || coalesce('/' || p_link_id, '')
    else '#/notifications'
  end;
$$;

revoke all on function private.email_link(text, text, uuid) from public, anon, authenticated;

-- As in 20261224000000_moderation_emails.sql, with the two listing lines,
-- their subjects and tag.listing. Neither names the job or the reason.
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
  "subject.listingApproved": {"cs": "Vaše nabídka byla schválena", "en": "Your job was approved"},
  "subject.listingDeclined": {"cs": "Vaše nabídka nebyla schválena", "en": "Your job wasn't approved"},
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
  "line.listingApproved": {"cs": "Moderace Gigvanty schválila vaši nabídku. Teď ji uvidí všichni na Gigvantě.", "en": "A Gigvanta moderator approved your job. It is now visible on Gigvanta."},
  "line.listingDeclined": {"cs": "Moderace Gigvanty vaši nabídku neschválila. Důvod a co upravit najdete u nabídky v sekci Moje nabídky.", "en": "A Gigvanta moderator didn't approve your job. The reason and what to change are with the job in My jobs."},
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
  "tag.listing": {"cs": "Nabídka", "en": "Listing"},
  "alerts.intro": {"cs": "Na Gigvantě přibyly nabídky, které odpovídají vašim uloženým hledáním.", "en": "There are new jobs on Gigvanta that match your saved searches."},
  "alerts.more": {"cs": "a další ({n})", "en": "and {n} more"},
  "alerts.count": {"cs": "Nové nabídky: {n}", "en": "New jobs: {n}"},
  "alerts.someSearch": {"cs": "Jedno z vašich uložených hledání", "en": "One of your saved searches"},
  "alerts.aJob": {"cs": "Jedna z nabídek", "en": "A job"},
  "alerts.why": {"cs": "Tento e-mail dostáváte, protože jste u uloženého hledání zapnuli e-maily.", "en": "You get this email because you turned on emails for a saved search."}
}$texts$::jsonb;
$fn$;

revoke all on function private.email_texts() from public, anon, authenticated;

-- As in 20261224000000_moderation_emails.sql; a listing_review item takes
-- line.listingApproved (lime) or line.listingDeclined (grey), tag.listing.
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
      when 'listing_review' then case v_item ->> 'title'
        when 'Listing approved' then 'listingApproved'
        when 'Listing not approved' then 'listingDeclined' end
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
                            when v_item ->> 'kind' = 'listing_review' then 'listing'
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
      'look', case when v_tag in ('tag.application', 'tag.accepted', 'tag.message')
                        or v_base = 'line.listingApproved' then 'lime'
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
