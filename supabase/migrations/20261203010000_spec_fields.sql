-- Spec fields and workflow rules (spec §5, §6, §7, §9).
--
--   * jobs.duration_kind     hours | day | days | ongoing        (duration filter)
--   * jobs.experience_level  none | some | experienced           (experience filter)
--   * profiles.experience    free text, <= 2000 characters       (worker experience)
--   * category "Social media" is now "Social media management" (apps released
--     before this change still send "Social media": it is renamed on the way in)
--   * applications: once a job is in progress it can only be completed (no
--     more rejecting or withdrawing it). The app itself moves one step at a
--     time (accept -> start -> confirm completion); the server deliberately
--     also accepts the employer's forward jumps along that path (for example
--     pending -> completed), because a device syncs only a row's latest state
--     and steps taken offline, or by apps released before this change (which
--     could complete straight from accepted), arrive as one update. Two
--     single-step updates allow the same, so this grants nothing new; it is
--     pinned down by test_employer_steps_taken_offline_arrive_as_one_jump.
--   * reviews: comment <= 1000 characters (rating 1..5, one review per
--     reviewer/target/job and "only the two sides of a completed application"
--     were already enforced by 20261202000000_microwork.sql)
--   * messages: body up to 4000 characters
--
-- Every statement can run on a database that already has some of it.

-- -----------------------------------------------------------------------------
-- 1. Jobs: duration kind and experience level
-- -----------------------------------------------------------------------------

alter table public.jobs add column if not exists duration_kind    text not null default 'hours';
alter table public.jobs add column if not exists experience_level text not null default 'none';

alter table public.jobs drop constraint if exists jobs_duration_kind_check;
alter table public.jobs add constraint jobs_duration_kind_check
  check (duration_kind in ('hours', 'day', 'days', 'ongoing'));
alter table public.jobs drop constraint if exists jobs_experience_level_check;
alter table public.jobs add constraint jobs_experience_level_check
  check (experience_level in ('none', 'some', 'experienced'));

-- -----------------------------------------------------------------------------
-- 2. Profiles: experience
-- -----------------------------------------------------------------------------

alter table public.profiles add column if not exists experience text not null default '';
alter table public.profiles drop constraint if exists profiles_experience_check;
alter table public.profiles add constraint profiles_experience_check check (char_length(experience) <= 2000);

-- -----------------------------------------------------------------------------
-- 3. Category name from the spec
-- -----------------------------------------------------------------------------

alter table public.jobs drop constraint if exists jobs_category_canonical;
update public.jobs set category = 'Social media management' where category = 'Social media';

-- Apps released before this change still offer "Social media"; rename it before
-- the CHECK below runs (BEFORE triggers always run before CHECK constraints),
-- so their new and edited jobs are kept instead of refused and undone locally.
create or replace function private.jobs_legacy_category()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if new.category = 'Social media' then
    new.category := 'Social media management';
  end if;
  return new;
end;
$$;

revoke all on function private.jobs_legacy_category() from public, anon, authenticated;

drop trigger if exists jobs_legacy_category on public.jobs;
create trigger jobs_legacy_category before insert or update of category on public.jobs
  for each row execute function private.jobs_legacy_category();

alter table public.jobs add constraint jobs_category_canonical check (category in (
  'Tutoring', 'Programming', 'Graphic design', 'Pet sitting', 'Gardening', 'Photography',
  'Event assistance', 'Retail assistance', 'Social media management', 'Freelancing', 'Household assistance'
)) not valid;

-- -----------------------------------------------------------------------------
-- 4. Length limits
-- -----------------------------------------------------------------------------

alter table public.messages drop constraint if exists messages_body_check;
alter table public.messages add constraint messages_body_check
  check (char_length(body) between 1 and 4000);

-- NOT VALID: older reviews (up to 2000 characters) stay as they are.
alter table public.reviews drop constraint if exists reviews_comment_check;
alter table public.reviews add constraint reviews_comment_check
  check (char_length(comment) <= 1000) not valid;

-- -----------------------------------------------------------------------------
-- 5. Application state machine (spec §9)
--   worker:   pending | accepted -> withdrawn; may edit cover_message while pending
--   employer: pending     -> accepted | rejected
--             accepted    -> in_progress | rejected
--             in_progress -> completed
--             (forward jumps along that path, e.g. accepted -> completed, are
--             accepted too: see below)
-- Setting the same status again is a no-op (safe for upserts and double clicks;
-- applications_after only acts on a real change, so no second transaction).
-- -----------------------------------------------------------------------------

create or replace function private.applications_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_is_employer boolean;
begin
  if current_user not in ('anon', 'authenticated') then return new; end if;

  if tg_op = 'INSERT' then
    if new.status <> 'pending' then
      raise exception 'new applications must be pending' using errcode = '42501';
    end if;
    return new;
  end if;

  if new.job_id is distinct from old.job_id or new.worker_id is distinct from old.worker_id then
    raise exception 'applications.job_id/worker_id cannot change' using errcode = '42501';
  end if;
  v_is_employer := private.is_job_employer(old.job_id);

  if new.status is distinct from old.status then
    if v_uid = old.worker_id then
      if not (new.status = 'withdrawn' and old.status in ('pending', 'accepted')) then
        raise exception 'workers can only withdraw a pending or accepted application' using errcode = '42501';
      end if;
    elsif v_is_employer then
      -- Forward along pending -> accepted -> in_progress -> completed. A
      -- device syncs only its latest state, so several steps the employer
      -- took offline can arrive as one jump; backwards is never allowed.
      if not ((old.status = 'pending'     and new.status in ('accepted', 'in_progress', 'completed', 'rejected'))
           or (old.status = 'accepted'    and new.status in ('in_progress', 'completed', 'rejected'))
           or (old.status = 'in_progress' and new.status = 'completed')) then
        raise exception 'employer cannot change status from % to %', old.status, new.status using errcode = '42501';
      end if;
    else
      raise exception 'not allowed' using errcode = '42501';
    end if;
  end if;

  if new.cover_message is distinct from old.cover_message
     and not (v_uid = old.worker_id and old.status = 'pending') then
    raise exception 'cover_message can only be edited by the worker while pending' using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke all on function private.applications_guard() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 6. Reviews: restate the insert rule (only the two sides of a completed
--    application, as yourself). One review per (job, reviewer, target) is the
--    table's unique key; rating 1..5 its CHECK.
-- -----------------------------------------------------------------------------

drop policy if exists reviews_insert_party on public.reviews;
create policy reviews_insert_party on public.reviews
  for insert to authenticated
  with check (reviewer_id = (select auth.uid())
              and reviewer_id <> target_id
              and rating between 1 and 5
              and private.can_review(job_id, target_id));

-- -----------------------------------------------------------------------------
-- 7. Website view: public_jobs gains the two new fields (appended, so the
--    existing columns keep their positions).
-- -----------------------------------------------------------------------------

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
       j.duration_kind, j.experience_level
  from public.jobs j
  join public.profiles p on p.id = j.employer_id
  left join lateral (
    select round(avg(rv.rating)::numeric, 2) as avg_rating, count(*)::int as review_count
      from public.reviews rv where rv.target_id = j.employer_id
  ) r on true
 where j.status = 'open' and not j.hidden;

-- -----------------------------------------------------------------------------
-- 8. Grants: anon reads columns only when granted by name.
-- -----------------------------------------------------------------------------

grant select (duration_kind, experience_level) on public.jobs to anon;
grant select (experience) on public.profiles to anon;
grant select on public.public_jobs to anon, authenticated;

notify pgrst, 'reload schema';
