-- =============================================================================
-- MicroWork online backend: complete schema (see docs/ONLINE_DESIGN.md)
--
-- Apply once on a fresh Supabase project, as the `postgres` role (Supabase SQL
-- editor or `supabase db push`). The script is re-runnable: tables use
-- `if not exists`, functions `create or replace`, triggers/policies are dropped
-- and recreated.
--
-- Security model (this database holds minors' data):
--   * RLS is enabled on every table; anon/authenticated get explicit, minimal
--     GRANTs (no DELETE anywhere: clients soft-delete with `deleted = true`).
--   * Private data (full name, birth year, phone) lives only in
--     private_details, which only its owner can read. Emails stay in auth.users.
--   * Internal helpers and trigger functions live in schema `private`, which
--     PostgREST does not expose. Every SECURITY DEFINER function pins
--     `search_path = public, pg_temp`.
--   * "Guard" triggers stop clients from changing columns they must not touch
--     (ids, role, birth year, moderation flags, status transitions, ...). They
--     only apply when the statement runs as `anon`/`authenticated`; trusted
--     SECURITY DEFINER code and service_role bypass them.
-- =============================================================================

create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 1. Tables
-- -----------------------------------------------------------------------------

create table if not exists public.profiles (
  id              uuid primary key references auth.users (id) on delete cascade,
  display_name    text not null default '',
  role            text not null check (role in ('worker', 'employer')),
  avatar_color    text not null default '#4F7CAC' check (char_length(avatar_color) <= 32),
  bio             text not null default '' check (char_length(bio) <= 2000),
  skills          text not null default '' check (char_length(skills) <= 1000),
  location        text not null default '' check (char_length(location) <= 200),
  private_profile boolean not null default false,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create table if not exists public.private_details (
  user_id    uuid primary key references public.profiles (id) on delete cascade,
  full_name  text not null check (char_length(btrim(full_name)) between 1 and 100),
  birth_year int check (birth_year between 1900 and 2100),
  phone      text not null default '' check (char_length(phone) <= 32),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.jobs (
  id           uuid primary key default gen_random_uuid(),
  employer_id  uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  title        text not null check (char_length(btrim(title)) between 1 and 200),
  description  text not null default '' check (char_length(description) <= 10000),
  category     text not null default '' check (char_length(category) <= 100),
  location     text not null default '' check (char_length(location) <= 200),
  payment_type text not null default 'hourly' check (payment_type in ('hourly', 'fixed')),
  payment      numeric(12, 2) not null check (payment > 0),
  duration     text not null default '' check (char_length(duration) <= 100),
  remote       boolean not null default false,
  skills       text not null default '' check (char_length(skills) <= 1000),
  status       text not null default 'open' check (status in ('open', 'closed', 'draft')),
  min_age      int not null default 15 check (min_age between 15 and 21),
  hidden       boolean not null default false,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table if not exists public.applications (
  id            uuid primary key default gen_random_uuid(),
  job_id        uuid not null references public.jobs (id) on delete cascade,
  worker_id     uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  cover_message text not null default '' check (char_length(cover_message) <= 2000),
  status        text not null default 'pending'
                check (status in ('pending', 'accepted', 'rejected', 'in_progress', 'completed', 'withdrawn')),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (job_id, worker_id)
);

create table if not exists public.conversations (
  id              uuid primary key default gen_random_uuid(),
  user_a          uuid not null references public.profiles (id) on delete cascade,
  user_b          uuid not null references public.profiles (id) on delete cascade,
  job_id          uuid references public.jobs (id) on delete cascade,
  last_message_at timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  check (user_a < user_b),
  -- one conversation per pair and job (a NULL job counts as one value)
  constraint conversations_pair_job_key unique nulls not distinct (user_a, user_b, job_id)
);

create table if not exists public.messages (
  id              uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations (id) on delete cascade,
  sender_id       uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  body            text not null check (char_length(body) between 1 and 2000),
  read            boolean not null default false,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create table if not exists public.reviews (
  id          uuid primary key default gen_random_uuid(),
  job_id      uuid not null references public.jobs (id) on delete cascade,
  reviewer_id uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  target_id   uuid not null references public.profiles (id) on delete cascade,
  rating      int not null check (rating between 1 and 5),
  comment     text not null default '' check (char_length(comment) <= 2000),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (reviewer_id <> target_id),
  unique (job_id, reviewer_id, target_id)
);

create table if not exists public.saved_jobs (
  user_id    uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  job_id     uuid not null references public.jobs (id) on delete cascade,
  deleted    boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_id, job_id)
);

create table if not exists public.blocked_users (
  blocker_id uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  blocked_id uuid not null references public.profiles (id) on delete cascade,
  deleted    boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);

create table if not exists public.reports (
  id          uuid primary key default gen_random_uuid(),
  reporter_id uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  target_kind text not null check (target_kind in ('job', 'user', 'message', 'post', 'comment')),
  target_id   uuid not null,
  reason      text not null default '' check (char_length(reason) <= 1000),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (reporter_id, target_kind, target_id)
);

create table if not exists public.notifications (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles (id) on delete cascade,
  kind       text not null,
  title      text not null default '',
  body       text not null default '',
  link_id    uuid,
  read       boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.transactions (
  id             uuid primary key default gen_random_uuid(),
  application_id uuid not null unique references public.applications (id) on delete cascade,
  amount         numeric(12, 2) not null,
  completed_at   timestamptz not null default now(),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

create table if not exists public.posts (
  id         uuid primary key default gen_random_uuid(),
  author_id  uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  body       text not null check (char_length(body) between 1 and 1000),
  deleted    boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.post_likes (
  post_id    uuid not null references public.posts (id) on delete cascade,
  user_id    uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  deleted    boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (post_id, user_id)
);

create table if not exists public.post_comments (
  id         uuid primary key default gen_random_uuid(),
  post_id    uuid not null references public.posts (id) on delete cascade,
  author_id  uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  body       text not null check (char_length(body) between 1 and 500),
  deleted    boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- -----------------------------------------------------------------------------
-- 2. Indexes (foreign keys, RLS lookups, and updated_at for incremental sync)
-- -----------------------------------------------------------------------------

create index if not exists profiles_updated_at_idx        on public.profiles (updated_at);
create index if not exists private_details_updated_at_idx on public.private_details (updated_at);
create index if not exists jobs_updated_at_idx            on public.jobs (updated_at);
create index if not exists jobs_employer_idx              on public.jobs (employer_id);
create index if not exists jobs_open_idx                  on public.jobs (created_at desc) where status = 'open' and not hidden;
create index if not exists applications_updated_at_idx    on public.applications (updated_at);
create index if not exists applications_worker_idx        on public.applications (worker_id);
create index if not exists conversations_updated_at_idx   on public.conversations (updated_at);
create index if not exists conversations_user_b_idx       on public.conversations (user_b);
create index if not exists conversations_job_idx          on public.conversations (job_id);
create index if not exists messages_updated_at_idx        on public.messages (updated_at);
create index if not exists messages_conversation_idx      on public.messages (conversation_id, created_at);
create index if not exists messages_sender_idx            on public.messages (sender_id);
create index if not exists reviews_updated_at_idx         on public.reviews (updated_at);
create index if not exists reviews_target_idx             on public.reviews (target_id);
create index if not exists reviews_reviewer_idx           on public.reviews (reviewer_id);
create index if not exists saved_jobs_updated_at_idx      on public.saved_jobs (updated_at);
create index if not exists saved_jobs_job_idx             on public.saved_jobs (job_id);
create index if not exists blocked_users_updated_at_idx   on public.blocked_users (updated_at);
create index if not exists blocked_users_blocked_idx      on public.blocked_users (blocked_id);
create index if not exists reports_updated_at_idx         on public.reports (updated_at);
create index if not exists reports_target_idx             on public.reports (target_kind, target_id);
create index if not exists notifications_updated_at_idx   on public.notifications (updated_at);
create index if not exists notifications_user_idx         on public.notifications (user_id, created_at desc);
create index if not exists transactions_updated_at_idx    on public.transactions (updated_at);
create index if not exists posts_updated_at_idx           on public.posts (updated_at);
create index if not exists posts_author_idx               on public.posts (author_id);
create index if not exists post_likes_updated_at_idx      on public.post_likes (updated_at);
create index if not exists post_likes_user_idx            on public.post_likes (user_id);
create index if not exists post_comments_updated_at_idx   on public.post_comments (updated_at);
create index if not exists post_comments_post_idx         on public.post_comments (post_id, created_at);
create index if not exists post_comments_author_idx       on public.post_comments (author_id);

-- -----------------------------------------------------------------------------
-- 3. Helper functions
-- -----------------------------------------------------------------------------

-- Conservative age of the current viewer: workers with a birth year get
-- (current year - birth_year - 1); everyone else 999 (no age limit).
create or replace function public.viewer_max_age()
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    (select extract(year from now())::int - d.birth_year - 1
       from public.profiles p
       join public.private_details d on d.user_id = p.id
      where p.id = auth.uid() and p.role = 'worker' and d.birth_year is not null),
    999);
$$;

-- True when a (non-deleted) block exists between a and b, in either direction.
-- A signed-in caller can only ask about pairs that include themselves (so the
-- function cannot be used to discover other people's blocks).
create or replace function public.is_blocked(a uuid, b uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case
    when auth.uid() is not null and auth.uid() is distinct from a and auth.uid() is distinct from b then false
    else exists (
      select 1 from public.blocked_users bu
       where not bu.deleted
         and ((bu.blocker_id = a and bu.blocked_id = b) or (bu.blocker_id = b and bu.blocked_id = a)))
  end;
$$;

-- Role of the current user ('worker' / 'employer' / null).
create or replace function private.my_role()
returns text
language sql stable security definer
set search_path = public, pg_temp
as $$ select role from public.profiles where id = auth.uid(); $$;

-- Is the current user the employer who owns this job?
create or replace function private.is_job_employer(p_job uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$ select exists (select 1 from public.jobs where id = p_job and employer_id = auth.uid()); $$;

-- Has the current user an application (any status) for this job? Keeps the
-- job readable for the applicant's history even if closed/hidden/over-age.
create or replace function private.has_applied(p_job uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$ select exists (select 1 from public.applications where job_id = p_job and worker_id = auth.uid()); $$;

-- Can the current user apply to this job right now?
-- open, not hidden, age limit satisfied, no block with the employer.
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
       and j.min_age <= public.viewer_max_age()
       and j.employer_id <> auth.uid()
       and not public.is_blocked(auth.uid(), j.employer_id));
$$;

-- Is the current user a participant of the conversation?
create or replace function private.is_conversation_participant(p_conv uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (select 1 from public.conversations c
                  where c.id = p_conv and auth.uid() in (c.user_a, c.user_b));
$$;

-- Is there a block between the two participants of the conversation?
create or replace function private.conversation_blocked(p_conv uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (select 1 from public.conversations c
                  where c.id = p_conv and public.is_blocked(c.user_a, c.user_b));
$$;

-- Is the current user the worker or the employer of the application?
create or replace function private.is_application_party(p_app uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (select 1 from public.applications a join public.jobs j on j.id = a.job_id
                  where a.id = p_app and auth.uid() in (a.worker_id, j.employer_id));
$$;

-- May the current user review p_target for p_job? Only the two sides of a
-- *completed* application for that job may review each other.
create or replace function private.can_review(p_job uuid, p_target uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.applications a join public.jobs j on j.id = a.job_id
     where a.job_id = p_job and a.status = 'completed'
       and ((a.worker_id = auth.uid() and j.employer_id = p_target)
         or (j.employer_id = auth.uid() and a.worker_id = p_target)));
$$;

-- Is the post visible to (and interactable for) the current user?
create or replace function private.post_visible(p_post uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (select 1 from public.posts p
                  where p.id = p_post and not p.deleted
                    and (p.author_id = auth.uid() or not public.is_blocked(auth.uid(), p.author_id)));
$$;

-- "Jana Novakova" -> "Jana N." (private) / "Jana Novakova" (public).
create or replace function private.format_display_name(p_full text, p_private boolean)
returns text
language plpgsql immutable
set search_path = public, pg_temp
as $$
declare
  parts text[] := regexp_split_to_array(btrim(coalesce(p_full, '')), '\s+');
  n int := coalesce(array_length(parts, 1), 0);
begin
  if n = 0 or parts[1] = '' then return ''; end if;
  if not p_private then return array_to_string(parts, ' '); end if;
  if n = 1 then return parts[1]; end if;
  return parts[1] || ' ' || upper(left(parts[n], 1)) || '.';
end;
$$;

-- Insert a notification (used by the triggers below only).
create or replace function private.notify(p_user uuid, p_kind text, p_title text, p_body text, p_link uuid)
returns void
language sql volatile security definer
set search_path = public, pg_temp
as $$
  insert into public.notifications (user_id, kind, title, body, link_id)
  values (p_user, p_kind, left(p_title, 200), left(coalesce(p_body, ''), 500), p_link);
$$;

-- -----------------------------------------------------------------------------
-- 4. Generic triggers: created_at / updated_at
-- -----------------------------------------------------------------------------

-- updated_at is always set by the server (clock_timestamp: distinct per row,
-- so `updated_at > cursor` pagination does not skip rows of one statement).
-- created_at may be supplied on insert (offline-created rows) but never changes.
create or replace function private.touch_updated_at()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'INSERT' then
    new.created_at := coalesce(new.created_at, now());
    if new.created_at > now() + interval '5 minutes' then new.created_at := now(); end if;
  else
    new.created_at := old.created_at;
  end if;
  new.updated_at := clock_timestamp();
  return new;
end;
$$;

do $$
declare t text;
begin
  foreach t in array array['profiles', 'private_details', 'jobs', 'applications', 'conversations',
                           'messages', 'reviews', 'saved_jobs', 'blocked_users', 'reports',
                           'notifications', 'transactions', 'posts', 'post_likes', 'post_comments']
  loop
    execute format('drop trigger if exists zz_touch_updated_at on public.%I', t);
    -- "zz_" so it runs after every other BEFORE trigger on the table
    execute format('create trigger zz_touch_updated_at before insert or update on public.%I
                    for each row execute function private.touch_updated_at()', t);
  end loop;
end $$;

-- -----------------------------------------------------------------------------
-- 5. Sign-up: auth.users -> profiles + private_details
-- -----------------------------------------------------------------------------

-- Reads raw_user_meta_data {full_name, role, birth_year}. Workers must give a
-- birth year with conservative age (current year - birth_year - 1) >= 15.
-- Raising here makes GoTrue reject the sign-up ("Database error saving new user").
create or replace function private.handle_new_user()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  meta    jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_name  text  := btrim(coalesce(meta ->> 'full_name', ''));
  v_role  text  := lower(btrim(coalesce(meta ->> 'role', '')));
  v_by_tx text  := btrim(coalesce(meta ->> 'birth_year', ''));
  v_by    int;
  v_year  int   := extract(year from now())::int;
  colors  text[] := array['#4F7CAC', '#E07A5F', '#3D9970', '#9B5DE5', '#F2A541', '#2A9D8F', '#D1495B', '#5C6BC0'];
begin
  if v_name = '' or char_length(v_name) > 100 then
    raise exception 'MW_SIGNUP: full_name is required (1..100 characters)' using errcode = '22023';
  end if;
  if v_role not in ('worker', 'employer') then
    raise exception 'MW_SIGNUP: role must be worker or employer' using errcode = '22023';
  end if;
  if v_by_tx <> '' then
    if v_by_tx !~ '^[0-9]{4}$' then
      raise exception 'MW_SIGNUP: birth_year must be a 4-digit year' using errcode = '22023';
    end if;
    v_by := v_by_tx::int;
    if v_by < 1900 or v_by > v_year then
      raise exception 'MW_SIGNUP: birth_year out of range' using errcode = '22023';
    end if;
  end if;
  if v_role = 'worker' then
    if v_by is null then
      raise exception 'MW_SIGNUP: workers must provide birth_year' using errcode = '22023';
    end if;
    if v_year - v_by - 1 < 15 then
      raise exception 'MW_SIGNUP: workers must be at least 15 years old' using errcode = '22023';
    end if;
  end if;

  insert into public.profiles (id, role, display_name, avatar_color)
  values (new.id, v_role, private.format_display_name(v_name, false),
          colors[1 + floor(random() * array_length(colors, 1))::int]);
  insert into public.private_details (user_id, full_name, birth_year)
  values (new.id, v_name, v_by);
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function private.handle_new_user();

-- -----------------------------------------------------------------------------
-- 6. Profiles / private details: display name + guards
-- -----------------------------------------------------------------------------

-- display_name is derived: full name, or "First L." when private_profile.
create or replace function private.profiles_display_name()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_full text;
begin
  select full_name into v_full from public.private_details where user_id = new.id;
  if v_full is not null then
    new.display_name := private.format_display_name(v_full, new.private_profile);
  elsif tg_op = 'UPDATE' then
    new.display_name := old.display_name;
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_display_name on public.profiles;
create trigger profiles_display_name before insert or update on public.profiles
  for each row execute function private.profiles_display_name();

-- Clients may not change their id or role (the role drives age checks).
create or replace function private.profiles_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'INSERT' then
      new.display_name := '';  -- recomputed from private_details
    else
      if new.id is distinct from old.id then
        raise exception 'profiles.id cannot change' using errcode = '42501';
      end if;
      if new.role is distinct from old.role then
        raise exception 'profiles.role cannot change' using errcode = '42501';
      end if;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before insert or update on public.profiles
  for each row execute function private.profiles_guard();

-- Keep profiles.display_name in sync when the full name changes.
create or replace function private.private_details_sync_name()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'INSERT' or new.full_name is distinct from old.full_name then
    update public.profiles set display_name = display_name where id = new.user_id;
  end if;
  return null;
end;
$$;

drop trigger if exists private_details_sync_name on public.private_details;
create trigger private_details_sync_name after insert or update on public.private_details
  for each row execute function private.private_details_sync_name();

-- Clients may not move the row to another user. The birth year can be filled
-- in if missing, and afterwards only moved LATER (making the person younger,
-- i.e. stricter), never earlier: otherwise a minor could edit it to unlock
-- 18+ jobs. Sending the unchanged value is fine.
create or replace function private.private_details_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare v_role text;
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'UPDATE' then
      if new.user_id is distinct from old.user_id then
        raise exception 'private_details.user_id cannot change' using errcode = '42501';
      end if;
      if old.birth_year is not null and (new.birth_year is null or new.birth_year < old.birth_year) then
        raise exception 'birth_year can only be corrected to a later year' using errcode = '42501';
      end if;
    end if;
    if new.birth_year is not null
       and (tg_op = 'INSERT' or new.birth_year is distinct from old.birth_year) then
      select role into v_role from public.profiles where id = new.user_id;
      if new.birth_year > extract(year from now())::int
         or (v_role = 'worker' and extract(year from now())::int - new.birth_year - 1 < 15) then
        raise exception 'workers must be at least 15 years old' using errcode = '42501';
      end if;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists private_details_guard on public.private_details;
create trigger private_details_guard before insert or update on public.private_details
  for each row execute function private.private_details_guard();

-- -----------------------------------------------------------------------------
-- 7. Jobs, applications, transactions
-- -----------------------------------------------------------------------------

-- `hidden` is moderation-only; employer_id cannot change.
create or replace function private.jobs_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'INSERT' then
      new.hidden := false;
    else
      if new.employer_id is distinct from old.employer_id then
        raise exception 'jobs.employer_id cannot change' using errcode = '42501';
      end if;
      new.hidden := old.hidden;  -- silently keep the moderation flag
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists jobs_guard on public.jobs;
create trigger jobs_guard before insert or update on public.jobs
  for each row execute function private.jobs_guard();

-- Application state machine.
--   worker:   pending/accepted -> withdrawn; may edit cover_message while pending
--   employer: pending -> accepted | rejected
--             accepted -> in_progress | completed | rejected
--             in_progress -> completed
-- Setting the same status again is a no-op (safe for upserts).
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
      if not ((old.status = 'pending'     and new.status in ('accepted', 'rejected'))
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

drop trigger if exists applications_guard on public.applications;
create trigger applications_guard before insert or update on public.applications
  for each row execute function private.applications_guard();

-- Notifications for applications + transaction on completion.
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
    -- new application -> employer
    perform private.notify(v_job.employer_id, 'application', 'New application',
                           format('%s applied to "%s"', v_worker, v_job.title), new.job_id);
    return null;
  end if;

  if new.status is distinct from old.status then
    if new.status = 'withdrawn' then
      perform private.notify(v_job.employer_id, 'application_withdrawn', 'Application withdrawn',
                             format('%s withdrew from "%s"', v_worker, v_job.title), new.job_id);
    else
      -- status change -> worker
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
      insert into public.transactions (application_id, amount, completed_at)
      values (new.id, v_job.payment, now())
      on conflict (application_id) do nothing;
    end if;
  end if;
  return null;
end;
$$;

drop trigger if exists applications_after on public.applications;
create trigger applications_after after insert or update on public.applications
  for each row execute function private.applications_after();

-- -----------------------------------------------------------------------------
-- 8. Conversations and messages
-- -----------------------------------------------------------------------------

create or replace function private.conversations_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') and tg_op = 'UPDATE' then
    if new.user_a is distinct from old.user_a or new.user_b is distinct from old.user_b
       or new.job_id is distinct from old.job_id then
      raise exception 'conversation participants/job cannot change' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists conversations_guard on public.conversations;
create trigger conversations_guard before update on public.conversations
  for each row execute function private.conversations_guard();

-- Messages are immutable for clients except the `read` flag.
create or replace function private.messages_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') and tg_op = 'UPDATE' then
    if new.conversation_id is distinct from old.conversation_id or new.sender_id is distinct from old.sender_id
       or new.body is distinct from old.body then
      raise exception 'only messages.read can be changed' using errcode = '42501';
    end if;
    -- only the recipient marks read; a sender's (re-)push keeps the flag as is
    if auth.uid() = old.sender_id then
      new.read := old.read;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists messages_guard on public.messages;
create trigger messages_guard before update on public.messages
  for each row execute function private.messages_guard();

-- New message: bump conversations.last_message_at and notify the other side.
create or replace function private.messages_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_conv   public.conversations%rowtype;
  v_other  uuid;
  v_sender text;
begin
  update public.conversations
     set last_message_at = greatest(coalesce(last_message_at, new.created_at), new.created_at)
   where id = new.conversation_id
  returning * into v_conv;
  v_other := case when v_conv.user_a = new.sender_id then v_conv.user_b else v_conv.user_a end;
  select display_name into v_sender from public.profiles where id = new.sender_id;
  perform private.notify(v_other, 'message', format('New message from %s', v_sender),
                         left(new.body, 120), new.conversation_id);
  return null;
end;
$$;

drop trigger if exists messages_after_insert on public.messages;
create trigger messages_after_insert after insert on public.messages
  for each row execute function private.messages_after_insert();

-- -----------------------------------------------------------------------------
-- 9. Reviews, reports, notifications
-- -----------------------------------------------------------------------------

create or replace function private.reviews_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_reviewer text; v_title text;
begin
  select display_name into v_reviewer from public.profiles where id = new.reviewer_id;
  select title into v_title from public.jobs where id = new.job_id;
  perform private.notify(new.target_id, 'review', 'New review',
                         format('%s rated you %s/5 for "%s"', v_reviewer, new.rating, v_title), new.job_id);
  return null;
end;
$$;

drop trigger if exists reviews_after_insert on public.reviews;
create trigger reviews_after_insert after insert on public.reviews
  for each row execute function private.reviews_after_insert();

-- 3 distinct reporters (other than the employer) hide a job.
create or replace function private.reports_hide_job()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_employer uuid; v_count int;
begin
  if new.target_kind <> 'job' then return null; end if;
  select employer_id into v_employer from public.jobs where id = new.target_id;
  if v_employer is null then return null; end if;
  select count(distinct reporter_id) into v_count
    from public.reports
   where target_kind = 'job' and target_id = new.target_id and reporter_id <> v_employer;
  if v_count >= 3 then
    update public.jobs set hidden = true where id = new.target_id and not hidden;
  end if;
  return null;
end;
$$;

drop trigger if exists reports_hide_job on public.reports;
create trigger reports_hide_job after insert on public.reports
  for each row execute function private.reports_hide_job();

-- Clients may only flip notifications.read.
create or replace function private.notifications_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') then
    if new.user_id is distinct from old.user_id or new.kind is distinct from old.kind
       or new.title is distinct from old.title or new.body is distinct from old.body
       or new.link_id is distinct from old.link_id then
      raise exception 'only notifications.read can be changed' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists notifications_guard on public.notifications;
create trigger notifications_guard before update on public.notifications
  for each row execute function private.notifications_guard();

-- -----------------------------------------------------------------------------
-- 10. Community feed, saved jobs, blocks: guards
-- -----------------------------------------------------------------------------

-- Posts/comments: author (and post) fixed; deleting scrubs the text and is
-- final (a deleted row stays deleted, so its text never comes back).
create or replace function private.feed_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'INSERT' then
      if new.deleted then raise exception 'cannot insert a deleted row' using errcode = '42501'; end if;
      return new;
    end if;
    if new.author_id is distinct from old.author_id then
      raise exception 'author_id cannot change' using errcode = '42501';
    end if;
    -- (posts has no post_id; compare via jsonb so the same function fits both)
    if (to_jsonb(new) ->> 'post_id') is distinct from (to_jsonb(old) ->> 'post_id') then
      raise exception 'post_id cannot change' using errcode = '42501';
    end if;
    if old.deleted then
      new.deleted := true;
      new.body := old.body;
    end if;
  end if;
  if new.deleted and (tg_op = 'INSERT' or not old.deleted) then
    new.body := '[deleted]';
  end if;
  return new;
end;
$$;

drop trigger if exists posts_guard on public.posts;
create trigger posts_guard before insert or update on public.posts
  for each row execute function private.feed_guard();
drop trigger if exists post_comments_guard on public.post_comments;
create trigger post_comments_guard before insert or update on public.post_comments
  for each row execute function private.feed_guard();

-- Composite-key rows (likes, saved jobs, blocks): the key cannot change,
-- only `deleted` toggles.
create or replace function private.toggle_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') then
    if (to_jsonb(new) - 'deleted' - 'created_at' - 'updated_at')
       is distinct from (to_jsonb(old) - 'deleted' - 'created_at' - 'updated_at') then
      raise exception 'only the deleted flag can change' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists post_likes_guard on public.post_likes;
create trigger post_likes_guard before update on public.post_likes
  for each row execute function private.toggle_guard();
drop trigger if exists saved_jobs_guard on public.saved_jobs;
create trigger saved_jobs_guard before update on public.saved_jobs
  for each row execute function private.toggle_guard();
drop trigger if exists blocked_users_guard on public.blocked_users;
create trigger blocked_users_guard before update on public.blocked_users
  for each row execute function private.toggle_guard();

-- -----------------------------------------------------------------------------
-- 11. Row level security
-- -----------------------------------------------------------------------------

alter table public.profiles        enable row level security;
alter table public.private_details enable row level security;
alter table public.jobs            enable row level security;
alter table public.applications    enable row level security;
alter table public.conversations   enable row level security;
alter table public.messages        enable row level security;
alter table public.reviews         enable row level security;
alter table public.saved_jobs      enable row level security;
alter table public.blocked_users   enable row level security;
alter table public.reports         enable row level security;
alter table public.notifications   enable row level security;
alter table public.transactions    enable row level security;
alter table public.posts           enable row level security;
alter table public.post_likes      enable row level security;
alter table public.post_comments   enable row level security;

-- Drop every existing policy on our tables so re-running gives a clean set.
do $$
declare r record;
begin
  for r in select schemaname, tablename, policyname from pg_policies
            where schemaname = 'public'
              and tablename in ('profiles', 'private_details', 'jobs', 'applications', 'conversations',
                                'messages', 'reviews', 'saved_jobs', 'blocked_users', 'reports',
                                'notifications', 'transactions', 'posts', 'post_likes', 'post_comments')
  loop
    execute format('drop policy %I on %I.%I', r.policyname, r.schemaname, r.tablename);
  end loop;
end $$;

-- profiles: public directory; each user manages only their own row.
create policy profiles_select_all on public.profiles
  for select to anon, authenticated using (true);
create policy profiles_insert_own on public.profiles
  for insert to authenticated with check (id = auth.uid());
create policy profiles_update_own on public.profiles
  for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

-- private_details: owner only, nobody else (not even anon) can read it.
create policy private_details_select_own on public.private_details
  for select to authenticated using (user_id = auth.uid());
create policy private_details_insert_own on public.private_details
  for insert to authenticated with check (user_id = auth.uid());
create policy private_details_update_own on public.private_details
  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- jobs
-- anon (website): open and not hidden.
create policy jobs_select_anon on public.jobs
  for select to anon using (status = 'open' and not hidden);
-- signed in: own jobs always; others only when not blocked either way, and
-- either (open, not hidden, age-appropriate) or the viewer has an application
-- for it (any status; even if now closed/hidden/above their age) so their
-- application history keeps the job. Blocking always wins.
create policy jobs_select_auth on public.jobs
  for select to authenticated using (
    employer_id = (select auth.uid())
    or (not public.is_blocked((select auth.uid()), employer_id)
        and ((status = 'open' and not hidden and min_age <= (select public.viewer_max_age()))
             or private.has_applied(id))));
-- only employers post jobs, always as themselves.
create policy jobs_insert_employer on public.jobs
  for insert to authenticated
  with check (employer_id = auth.uid() and private.my_role() = 'employer');
-- owner edits (status open/closed/draft, details). `hidden` is guarded.
create policy jobs_update_own on public.jobs
  for update to authenticated using (employer_id = auth.uid()) with check (employer_id = auth.uid());

-- applications: visible to the worker and to the job's employer.
create policy applications_select_parties on public.applications
  for select to authenticated using (worker_id = auth.uid() or private.is_job_employer(job_id));
-- workers apply as themselves to open, visible, age-appropriate, unblocked jobs.
create policy applications_insert_worker on public.applications
  for insert to authenticated
  with check (worker_id = auth.uid()
              and status = 'pending'
              and private.my_role() = 'worker'
              and private.job_open_for_viewer(job_id));
-- both sides may update; which status changes are allowed is enforced by
-- applications_guard (employer: accept/reject/start/complete; worker: withdraw).
create policy applications_update_parties on public.applications
  for update to authenticated
  using (worker_id = auth.uid() or private.is_job_employer(job_id))
  with check (worker_id = auth.uid() or private.is_job_employer(job_id));

-- conversations: participants only; cannot start one across a block.
create policy conversations_select_participants on public.conversations
  for select to authenticated using (auth.uid() in (user_a, user_b));
create policy conversations_insert_participant on public.conversations
  for insert to authenticated
  with check (auth.uid() in (user_a, user_b) and not public.is_blocked(user_a, user_b));
create policy conversations_update_participants on public.conversations
  for update to authenticated
  using (auth.uid() in (user_a, user_b)) with check (auth.uid() in (user_a, user_b));

-- messages: participants read; send as yourself, never across a block.
create policy messages_select_participants on public.messages
  for select to authenticated using (private.is_conversation_participant(conversation_id));
create policy messages_insert_participant on public.messages
  for insert to authenticated
  with check (sender_id = auth.uid()
              and private.is_conversation_participant(conversation_id)
              and not private.conversation_blocked(conversation_id));
-- participants mark read (messages_guard allows only `read` to change).
create policy messages_update_participants on public.messages
  for update to authenticated
  using (private.is_conversation_participant(conversation_id))
  with check (private.is_conversation_participant(conversation_id));

-- reviews: public; only between the two sides of a completed application.
create policy reviews_select_all on public.reviews
  for select to anon, authenticated using (true);
create policy reviews_insert_party on public.reviews
  for insert to authenticated
  with check (reviewer_id = auth.uid() and private.can_review(job_id, target_id));

-- saved_jobs: owner only.
create policy saved_jobs_select_own on public.saved_jobs
  for select to authenticated using (user_id = auth.uid());
create policy saved_jobs_insert_own on public.saved_jobs
  for insert to authenticated with check (user_id = auth.uid());
create policy saved_jobs_update_own on public.saved_jobs
  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- blocked_users: owner only (the blocked person cannot see who blocked them).
create policy blocked_users_select_own on public.blocked_users
  for select to authenticated using (blocker_id = auth.uid());
create policy blocked_users_insert_own on public.blocked_users
  for insert to authenticated with check (blocker_id = auth.uid());
create policy blocked_users_update_own on public.blocked_users
  for update to authenticated using (blocker_id = auth.uid()) with check (blocker_id = auth.uid());

-- reports: file as yourself, read only your own; no updates.
create policy reports_select_own on public.reports
  for select to authenticated using (reporter_id = auth.uid());
create policy reports_insert_own on public.reports
  for insert to authenticated with check (reporter_id = auth.uid());

-- notifications: owner reads and marks read; rows come from triggers only.
create policy notifications_select_own on public.notifications
  for select to authenticated using (user_id = auth.uid());
create policy notifications_update_own on public.notifications
  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- transactions: worker or employer of the application; rows from trigger only.
create policy transactions_select_parties on public.transactions
  for select to authenticated using (private.is_application_party(application_id));

-- posts: anon sees non-deleted; signed-in users see everything (including
-- soft-deleted rows, so deletions sync) except authors blocked either way.
create policy posts_select_anon on public.posts
  for select to anon using (not deleted);
create policy posts_select_auth on public.posts
  for select to authenticated
  using (author_id = (select auth.uid()) or not public.is_blocked((select auth.uid()), author_id));
create policy posts_insert_own on public.posts
  for insert to authenticated with check (author_id = auth.uid());
create policy posts_update_own on public.posts
  for update to authenticated using (author_id = auth.uid()) with check (author_id = auth.uid());

-- post_comments: like posts; commenting requires a visible, non-deleted post.
create policy post_comments_select_anon on public.post_comments
  for select to anon
  using (not deleted and exists (select 1 from public.posts p where p.id = post_id and not p.deleted));
create policy post_comments_select_auth on public.post_comments
  for select to authenticated
  using (author_id = (select auth.uid()) or not public.is_blocked((select auth.uid()), author_id));
create policy post_comments_insert_own on public.post_comments
  for insert to authenticated
  with check (author_id = auth.uid() and private.post_visible(post_id));
create policy post_comments_update_own on public.post_comments
  for update to authenticated using (author_id = auth.uid()) with check (author_id = auth.uid());

-- post_likes: public counts; like as yourself on a visible post; toggle via `deleted`.
create policy post_likes_select_anon on public.post_likes
  for select to anon using (not deleted);
create policy post_likes_select_auth on public.post_likes
  for select to authenticated using (true);
create policy post_likes_insert_own on public.post_likes
  for insert to authenticated
  with check (user_id = auth.uid() and private.post_visible(post_id));
create policy post_likes_update_own on public.post_likes
  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- -----------------------------------------------------------------------------
-- 12. Website views (RLS of the caller applies: security_invoker)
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
       j.created_at, j.updated_at
  from public.jobs j
  join public.profiles p on p.id = j.employer_id
  left join lateral (
    select round(avg(rv.rating)::numeric, 2) as avg_rating, count(*)::int as review_count
      from public.reviews rv where rv.target_id = j.employer_id
  ) r on true
 where j.status = 'open' and not j.hidden;

create or replace view public.public_feed with (security_invoker = on) as
select po.id,
       po.author_id,
       pr.display_name  as author_name,
       pr.avatar_color  as author_avatar_color,
       po.body,
       po.created_at,
       po.updated_at,
       (select count(*)::int from public.post_likes l    where l.post_id = po.id and not l.deleted) as like_count,
       (select count(*)::int from public.post_comments c where c.post_id = po.id and not c.deleted) as comment_count
  from public.posts po
  join public.profiles pr on pr.id = po.author_id
 where not po.deleted;

-- -----------------------------------------------------------------------------
-- 13. Grants (explicit and minimal; Supabase's defaults grant ALL, so revoke first)
-- -----------------------------------------------------------------------------

revoke all on all tables in schema public from anon, authenticated, public;

-- anon (website): read-only, column lists spelled out so a column added later
-- is NOT readable by anon until it is granted deliberately.
grant select (id, display_name, role, avatar_color, bio, skills, location, private_profile, created_at, updated_at)
  on public.profiles to anon;
grant select (id, employer_id, title, description, category, location, payment_type, payment, duration,
              remote, skills, status, min_age, hidden, created_at, updated_at)
  on public.jobs to anon;
grant select (id, job_id, reviewer_id, target_id, rating, comment, created_at, updated_at)
  on public.reviews to anon;
grant select (id, author_id, body, deleted, created_at, updated_at) on public.posts to anon;
grant select (id, post_id, author_id, body, deleted, created_at, updated_at) on public.post_comments to anon;
grant select (post_id, user_id, deleted, created_at, updated_at) on public.post_likes to anon;
grant select on public.public_jobs, public.public_feed to anon;

-- authenticated: no DELETE anywhere (soft delete only).
grant select, insert, update on
  public.profiles, public.private_details, public.jobs, public.applications,
  public.conversations, public.messages, public.saved_jobs, public.blocked_users,
  public.posts, public.post_comments, public.post_likes
  to authenticated;
grant select, insert on public.reviews, public.reports to authenticated;
grant select, update on public.notifications to authenticated;
grant select on public.transactions to authenticated;
grant select on public.public_jobs, public.public_feed to authenticated;

grant all on all tables in schema public to service_role;

-- Functions: nothing is executable by default.
revoke all on all functions in schema private from public, anon, authenticated;
revoke all on function public.viewer_max_age() from public, anon, authenticated;
revoke all on function public.is_blocked(uuid, uuid) from public, anon, authenticated;

-- Helpers referenced by policies must be executable by `authenticated`.
grant execute on function public.viewer_max_age() to authenticated, service_role;
grant execute on function public.is_blocked(uuid, uuid) to authenticated, service_role;
grant execute on function
  private.my_role(), private.is_job_employer(uuid), private.has_applied(uuid),
  private.job_open_for_viewer(uuid), private.is_conversation_participant(uuid),
  private.conversation_blocked(uuid), private.is_application_party(uuid),
  private.can_review(uuid, uuid), private.post_visible(uuid)
  to authenticated, service_role;

-- Future objects created by `postgres` in public are not auto-exposed either.
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;

notify pgrst, 'reload schema';
