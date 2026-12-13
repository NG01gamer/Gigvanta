-- Marketing: Gigvanta's own short advertisements, made by the generator
-- (marketing/, run with the service key), checked by a person in the admins'
-- Marketing page (#/marketing) and only then scheduled and published.
--
--   * Eight tables, reached by nobody but the service key and the admins'
--     `marketing_*` functions (row-level security on, no policies, no grants
--     to anon or authenticated): the settings (one row), campaigns, ads, the
--     four social accounts, the numbers each ad got, the log, sign-ups per
--     day, and what the optional Claude API calls cost.
--   * Nothing is published without a person's approval: the generator only
--     adds ads waiting for review, and only an admin approves, rejects,
--     schedules or withdraws one (a trigger holds this for every key,
--     the service key too). The publisher only records what happened to an
--     ad a person scheduled.
--   * No paid advertising: the paid budget is 0 and a check constraint keeps
--     it there. The emergency stop switches automation off, sends scheduled
--     ads back to approved, and only the stop button lifts it.
--   * Sign-ups from a campaign's link are a count per Prague day, campaign,
--     source and role (worker, employer, unknown); never a person. The link's
--     utm_campaign and utm_source are taken out of the account's sign-up
--     details before they are stored, and out of the copy Auth keeps in the
--     account's identity (triggers marketing_attribution on auth.users and
--     auth.identities), so no account keeps them.
--   * A private Storage bucket, `marketing`, for the videos, posters and
--     captions (ads/<YYYY-MM-DD>/<ad id>.<mp4|jpg|png|srt>): the service key
--     writes, admins download.
--
-- Additive: new tables, functions, a bucket with one policy and a trigger on
-- each of auth.users and auth.identities. No existing function is redefined
-- and no grant on one changes. Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Tables
-- -----------------------------------------------------------------------------

create table if not exists public.marketing_settings (
  id                    int primary key default 1 check (id = 1),
  automation_enabled    boolean not null default false,
  emergency_stop        boolean not null default false,
  concepts_per_day      int not null default 1 check (concepts_per_day between 0 and 10),
  variants_per_concept  int not null default 2 check (variants_per_concept between 1 and 4),
  formats               text[] not null default '{vertical}'
                        check (cardinality(formats) >= 1
                               and formats <@ array['vertical', 'square', 'landscape', 'static-square',
                                                    'static-vertical']),
  languages             text[] not null default '{cs,en}'
                        check (cardinality(languages) >= 1 and languages <@ array['cs', 'en']),
  ai_enabled            boolean not null default false,
  ai_monthly_budget_usd numeric(8,2) not null default 0 check (ai_monthly_budget_usd between 0 and 50),
  -- Gigvanta runs no paid advertising: changing this needs a new migration.
  paid_ads_budget_czk   numeric not null default 0 constraint marketing_settings_no_paid_ads
                        check (paid_ads_budget_czk = 0),
  updated_at            timestamptz not null default now(),
  updated_by            uuid references public.profiles(id) on delete set null,
  constraint marketing_settings_stop_holds check (not (automation_enabled and emergency_stop))
);

insert into public.marketing_settings (id) values (1) on conflict (id) do nothing;

create table if not exists public.marketing_campaigns (
  id           uuid primary key default gen_random_uuid(),
  name         text not null check (char_length(btrim(name)) between 1 and 80),
  objective    text not null check (objective in ('awareness', 'worker_signups', 'employer_signups', 'feature')),
  audience     text not null check (audience in ('workers', 'employers', 'parents', 'all')),
  languages    text[] not null default '{cs,en}'
               check (cardinality(languages) >= 1 and languages <@ array['cs', 'en']),
  platforms    text[] not null default '{}'
               check (platforms <@ array['tiktok', 'instagram', 'youtube', 'facebook']),
  status       text not null default 'draft' check (status in ('draft', 'active', 'paused', 'ended')),
  utm_campaign text not null unique check (utm_campaign ~ '^[a-z0-9-]{3,40}$'),
  starts_on    date,
  ends_on      date,
  notes        text check (char_length(notes) <= 2000),
  created_at   timestamptz not null default now(),
  created_by   uuid references public.profiles(id) on delete set null,
  constraint marketing_campaigns_dates check (starts_on is null or ends_on is null or ends_on >= starts_on)
);

create table if not exists public.marketing_ads (
  id            uuid primary key default gen_random_uuid(),
  campaign_id   uuid references public.marketing_campaigns(id) on delete set null,
  template      text not null check (template in ('ad30', 'hire20', 'feature15', 'static')),
  -- {hook, lines, facts (the fact ids used), storyboard}
  concept       jsonb not null default '{}'::jsonb check (jsonb_typeof(concept) = 'object'),
  lang          text not null check (lang in ('cs', 'en')),
  format        text not null check (format in ('vertical', 'square', 'landscape', 'static-square',
                                                 'static-vertical')),
  variant       text not null default 'A' check (variant ~ '^[A-Za-z0-9-]{1,16}$'),
  status        text not null default 'pending_review'
                check (status in ('pending_review', 'approved', 'rejected', 'scheduled', 'published', 'failed',
                                  'withdrawn')),
  check_report  jsonb,
  -- Object keys in the `marketing` bucket: ads/<YYYY-MM-DD>/<ad id>.<ext>.
  video_path    text check (video_path ~ '^ads/[0-9]{4}-[0-9]{2}-[0-9]{2}/[A-Za-z0-9_-]{1,64}\.(mp4|jpg|png|srt)$'),
  poster_path   text check (poster_path ~ '^ads/[0-9]{4}-[0-9]{2}-[0-9]{2}/[A-Za-z0-9_-]{1,64}\.(mp4|jpg|png|srt)$'),
  caption       text check (char_length(caption) <= 2200),
  hashtags      text[] check (cardinality(hashtags) <= 30),
  -- Where the ad sends people: always gigvanta.eu.
  link          text check (link ~ '^https://gigvanta\.eu(/|$)' and char_length(link) <= 500),
  platform      text check (platform in ('tiktok', 'instagram', 'youtube', 'facebook')),
  scheduled_for timestamptz,
  published_at  timestamptz,
  post_id       text check (char_length(post_id) <= 200),
  post_url      text check (post_url ~ '^https://' and char_length(post_url) <= 500),
  error         text check (char_length(error) <= 2000),
  created_at    timestamptz not null default now(),
  created_by    text not null default 'generator' check (char_length(created_by) between 1 and 40),
  reviewed_by   uuid references public.profiles(id) on delete set null,
  reviewed_at   timestamptz,
  review_note   text check (char_length(review_note) <= 500),
  constraint marketing_ads_scheduled_where check (status <> 'scheduled' or (platform is not null
                                                                             and scheduled_for is not null))
);

create index if not exists marketing_ads_status_idx on public.marketing_ads (status, created_at desc);
create index if not exists marketing_ads_due_idx on public.marketing_ads (scheduled_for) where status = 'scheduled';

create table if not exists public.marketing_accounts (
  platform        text primary key check (platform in ('tiktok', 'instagram', 'youtube', 'facebook')),
  handle          text check (char_length(handle) between 1 and 100),
  status          text not null default 'not_connected' check (status in ('not_connected', 'connected', 'error')),
  last_checked_at timestamptz,
  last_error      text check (char_length(last_error) <= 2000)
);

insert into public.marketing_accounts (platform)
values ('tiktok'), ('instagram'), ('youtube'), ('facebook')
on conflict (platform) do nothing;

create table if not exists public.marketing_metrics (
  id          bigint generated always as identity primary key,
  ad_id       uuid not null references public.marketing_ads(id) on delete cascade,
  platform    text check (platform in ('tiktok', 'instagram', 'youtube', 'facebook')),
  captured_at timestamptz not null default now(),
  views       bigint check (views >= 0),
  likes       bigint check (likes >= 0),
  comments    bigint check (comments >= 0),
  shares      bigint check (shares >= 0),
  clicks      bigint check (clicks >= 0)
);

create index if not exists marketing_metrics_ad_idx on public.marketing_metrics (ad_id, captured_at desc);

create table if not exists public.marketing_events (
  id      bigint generated always as identity primary key,
  at      timestamptz not null default now(),
  actor   uuid references public.profiles(id) on delete set null,
  source  text not null check (source in ('admin', 'generator', 'publisher', 'metrics', 'system')),
  kind    text not null check (char_length(kind) between 1 and 60),
  ad_id   uuid references public.marketing_ads(id) on delete set null,
  details jsonb
);

create index if not exists marketing_events_ad_idx on public.marketing_events (ad_id) where ad_id is not null;

-- A count, never a person: no column can hold who signed up.
create table if not exists public.marketing_signups (
  day          date not null,
  utm_campaign text not null check (utm_campaign ~ '^[a-z0-9-]{3,40}$'),
  utm_source   text not null check (utm_source ~ '^[a-z0-9-]{1,20}$'),
  role         text not null check (role in ('worker', 'employer', 'unknown')),
  count        int not null default 0 check (count >= 0),
  primary key (day, utm_campaign, utm_source, role)
);

create table if not exists public.marketing_spend (
  id      bigint generated always as identity primary key,
  at      timestamptz not null default now(),
  kind    text not null check (kind in ('ai')),
  usd     numeric(10,4) not null check (usd >= 0),
  details jsonb
);

create index if not exists marketing_spend_at_idx on public.marketing_spend (at);

-- Row-level security on with no policies: only service_role (which bypasses
-- it) and the security-definer functions below reach these rows.
do $$
declare
  t text;
begin
  foreach t in array array['marketing_settings', 'marketing_campaigns', 'marketing_ads', 'marketing_accounts',
                           'marketing_metrics', 'marketing_events', 'marketing_signups', 'marketing_spend'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
  end loop;
end;
$$;

-- The numbering of the log, the metrics and the spend: the service key's only.
revoke all on sequence public.marketing_events_id_seq, public.marketing_metrics_id_seq,
  public.marketing_spend_id_seq from public, anon, authenticated;
grant usage, select on sequence public.marketing_events_id_seq, public.marketing_metrics_id_seq,
  public.marketing_spend_id_seq to service_role;

-- -----------------------------------------------------------------------------
-- 2. No ad skips a person's review
-- -----------------------------------------------------------------------------

-- The generator only adds ads waiting for review. From there, only an admin
-- (through the functions below) approves or rejects, schedules, unschedules
-- or withdraws; the publisher (service key) only records that a scheduled ad
-- was published or failed. Published, rejected and withdrawn are final. Any
-- other change of status is refused: 42501 review_first (the step needs an
-- admin, or skips the review) or ad_state (no such step).
create or replace function private.marketing_ads_guard()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_step  text;
  v_admin boolean;
begin
  if tg_op = 'INSERT' then
    if new.status <> 'pending_review' or new.reviewed_by is not null or new.reviewed_at is not null
       or new.review_note is not null then
      raise exception 'a new ad waits for a person''s review' using errcode = '42501', hint = 'review_first';
    end if;
    return new;
  end if;
  if new.status is not distinct from old.status then
    return new;
  end if;
  v_step := old.status || '>' || new.status;
  v_admin := private.is_admin(auth.uid());
  if v_step in ('pending_review>approved', 'pending_review>rejected', 'approved>scheduled', 'approved>withdrawn',
                'scheduled>approved', 'scheduled>withdrawn', 'failed>scheduled', 'failed>withdrawn') then
    if not v_admin then
      raise exception 'only an admin decides this, in the Marketing page' using errcode = '42501',
        hint = 'review_first';
    end if;
  elsif v_step not in ('scheduled>published', 'scheduled>failed') then
    if old.status = 'pending_review' then
      raise exception 'an ad waiting for review can only be approved or rejected' using errcode = '42501',
        hint = 'review_first';
    end if;
    raise exception 'an ad can''t go from % to %', old.status, new.status using errcode = '42501',
      hint = 'ad_state';
  end if;
  return new;
end;
$$;

drop trigger if exists marketing_ads_guard on public.marketing_ads;
create trigger marketing_ads_guard before insert or update on public.marketing_ads
  for each row execute function private.marketing_ads_guard();

-- -----------------------------------------------------------------------------
-- 3. Sign-ups from a campaign's link
-- -----------------------------------------------------------------------------

-- The website adds utm_campaign and utm_source from the page's address to the
-- sign-up details. A new account whose utm_campaign is a campaign's counts
-- one in marketing_signups for the day in Prague, the source
-- (^[a-z0-9-]{1,20}$, else 'unknown') and the role (worker, employer, else
-- 'unknown'). Both keys are then removed from the details before the row is
-- stored, on every later change of the details too, so no account keeps
-- them. A bad value is ignored; this never stops a sign-up.
create or replace function private.marketing_attribution()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_meta     jsonb;
  v_campaign text;
  v_source   text;
  v_role     text;
begin
  if tg_op = 'INSERT' then
    begin
      v_meta := new.raw_user_meta_data;
      if jsonb_typeof(v_meta) = 'object' and jsonb_typeof(v_meta -> 'utm_campaign') = 'string' then
        v_campaign := v_meta ->> 'utm_campaign';
        if v_campaign ~ '^[a-z0-9-]{3,40}$'
           and exists (select 1 from public.marketing_campaigns c where c.utm_campaign = v_campaign) then
          v_source := case when jsonb_typeof(v_meta -> 'utm_source') = 'string'
                            and (v_meta ->> 'utm_source') ~ '^[a-z0-9-]{1,20}$'
                           then v_meta ->> 'utm_source' else 'unknown' end;
          v_role := lower(btrim(coalesce(case when jsonb_typeof(v_meta -> 'role') = 'string'
                                              then v_meta ->> 'role' end, '')));
          if v_role not in ('worker', 'employer') then
            v_role := 'unknown';
          end if;
          insert into public.marketing_signups as s (day, utm_campaign, utm_source, role, count)
          values ((now() at time zone 'Europe/Prague')::date, v_campaign, v_source, v_role, 1)
          on conflict (day, utm_campaign, utm_source, role) do update set count = s.count + 1;
        end if;
      end if;
    exception when others then
      null;  -- attribution never stops a sign-up
    end;
  end if;
  if jsonb_typeof(new.raw_user_meta_data) = 'object'
     and (new.raw_user_meta_data ? 'utm_campaign' or new.raw_user_meta_data ? 'utm_source') then
    new.raw_user_meta_data := new.raw_user_meta_data - 'utm_campaign' - 'utm_source';
  end if;
  return new;
end;
$$;

-- Before the row is stored, so the link never reaches it; on later changes of
-- the details too (Auth writes them back when it confirms an account).
create or replace trigger marketing_attribution
  before insert or update of raw_user_meta_data on auth.users
  for each row execute function private.marketing_attribution();

-- Auth also copies the sign-up details into the account's email identity
-- (auth.identities.identity_data, next to its user_id) and writes that copy
-- again from what it holds, as when it merges email_verified in on
-- confirmation. Both keys come out of it too, before every write. Nothing
-- else is changed, and this never stops a sign-up or a sign-in.
create or replace function private.marketing_attribution_identity()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  begin
    if jsonb_typeof(new.identity_data) = 'object'
       and (new.identity_data ? 'utm_campaign' or new.identity_data ? 'utm_source') then
      new.identity_data := new.identity_data - 'utm_campaign' - 'utm_source';
    end if;
  exception when others then
    null;
  end;
  return new;
end;
$$;

create or replace trigger marketing_attribution
  before insert or update of identity_data on auth.identities
  for each row execute function private.marketing_attribution_identity();

-- Rows written before these triggers (none are expected): the two keys out.
update auth.users set raw_user_meta_data = raw_user_meta_data - 'utm_campaign' - 'utm_source'
 where jsonb_typeof(raw_user_meta_data) = 'object'
   and (raw_user_meta_data ? 'utm_campaign' or raw_user_meta_data ? 'utm_source');
update auth.identities set identity_data = identity_data - 'utm_campaign' - 'utm_source'
 where jsonb_typeof(identity_data) = 'object'
   and (identity_data ? 'utm_campaign' or identity_data ? 'utm_source');

-- -----------------------------------------------------------------------------
-- 4. Helpers
-- -----------------------------------------------------------------------------

create or replace function private.marketing_log(p_actor uuid, p_source text, p_kind text, p_ad uuid,
                                                 p_details jsonb default null)
returns void
language sql volatile security definer
set search_path = ''
as $$
  insert into public.marketing_events (actor, source, kind, ad_id, details)
  values (p_actor, p_source, p_kind, p_ad, p_details);
$$;

create or replace function private.marketing_settings_json()
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select to_jsonb(s) from public.marketing_settings s where s.id = 1;
$$;

-- An admin's note on an ad: white space folded, null when empty, at most 500
-- characters (400 note_long).
create or replace function private.marketing_note(p_note text)
returns text
language plpgsql immutable
set search_path = ''
as $$
declare
  v text := nullif(btrim(regexp_replace(coalesce(p_note, ''), '\s+', ' ', 'g')), '');
begin
  if char_length(v) > 500 then
    raise exception 'the note is too long (at most 500 characters)' using errcode = '22001', hint = 'note_long';
  end if;
  return v;
end;
$$;

-- A JSON array of strings, every one from p_allowed, as a sorted set in the
-- order of p_allowed; null when it isn't one (the caller raises).
create or replace function private.marketing_pick(p_value jsonb, p_allowed text[])
returns text[]
language sql immutable
set search_path = ''
as $$
  select case
    when jsonb_typeof(p_value) <> 'array' then null
    when exists (select 1 from jsonb_array_elements(p_value) e
                  where jsonb_typeof(e) <> 'string' or not (e #>> '{}') = any (p_allowed)) then null
    else array(select a from unnest(p_allowed) with ordinality u(a, n)
                where exists (select 1 from jsonb_array_elements_text(p_value) x where x = a) order by n)
  end;
$$;

-- 'YYYY-MM-DD' as a date; null for null or a day that doesn't exist.
create or replace function private.marketing_date(p text)
returns date
language plpgsql immutable
set search_path = ''
as $$
begin
  return p::date;
exception when others then
  return null;
end;
$$;

-- One ad as JSON, with its campaign's name and link.
create or replace function private.marketing_ad_json(p_ad uuid)
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select to_jsonb(a) || jsonb_build_object('campaign_name', c.name, 'campaign_utm', c.utm_campaign)
    from public.marketing_ads a
    left join public.marketing_campaigns c on c.id = a.campaign_id
   where a.id = p_ad;
$$;

-- -----------------------------------------------------------------------------
-- 5. What admins call (everyone else: 403 not_admin)
-- -----------------------------------------------------------------------------

-- {settings, counts (per status), accounts (tiktok, instagram, youtube,
-- facebook), events (the newest 20), ai_spend_month_usd (this Prague month)}.
create or replace function public.marketing_overview()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.admin_caller();
  return jsonb_build_object(
    'settings', private.marketing_settings_json(),
    'counts', (select jsonb_object_agg(s.status, (select count(*) from public.marketing_ads a
                                                  where a.status = s.status))
                 from unnest(array['pending_review', 'approved', 'rejected', 'scheduled', 'published', 'failed',
                                   'withdrawn']) s(status)),
    'accounts', coalesce((select jsonb_agg(to_jsonb(x) order by array_position(
                                   array['tiktok', 'instagram', 'youtube', 'facebook'], x.platform))
                            from public.marketing_accounts x), '[]'::jsonb),
    'events', coalesce((select jsonb_agg(e.j order by e.id desc)
                          from (select ev.id, to_jsonb(ev) || jsonb_build_object('actor_name', p.display_name) as j
                                  from public.marketing_events ev
                                  left join public.profiles p on p.id = ev.actor
                                 order by ev.id desc limit 20) e), '[]'::jsonb),
    'ai_spend_month_usd', coalesce((select sum(sp.usd) from public.marketing_spend sp
                                     where sp.kind = 'ai'
                                       and sp.at >= date_trunc('month', now() at time zone 'Europe/Prague')
                                                    at time zone 'Europe/Prague'), 0),
    'campaigns_active', (select count(*) from public.marketing_campaigns c where c.status = 'active'));
end;
$$;

-- Ads, newest first: all of them or those with one status; 1..200 (default
-- 50). Each with campaign_name and campaign_utm. 400 bad_status.
create or replace function public.marketing_list_ads(p_status text default null, p_limit int default 50)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int := least(greatest(coalesce(p_limit, 50), 1), 200);
begin
  perform private.admin_caller();
  if p_status is not null and p_status not in ('pending_review', 'approved', 'rejected', 'scheduled', 'published',
                                                'failed', 'withdrawn') then
    raise exception 'unknown status' using errcode = '22023', hint = 'bad_status';
  end if;
  return coalesce((
    select jsonb_agg(x.j order by x.created_at desc, x.id)
      from (select a.id, a.created_at,
                   to_jsonb(a) || jsonb_build_object('campaign_name', c.name, 'campaign_utm', c.utm_campaign) as j
              from public.marketing_ads a
              left join public.marketing_campaigns c on c.id = a.campaign_id
             where p_status is null or a.status = p_status
             order by a.created_at desc, a.id
             limit v_limit) x), '[]'::jsonb);
end;
$$;

-- Approves or rejects an ad waiting for review, with an optional note.
-- Returns the ad. 400 bad_decision, note_long; 403 ad_not_pending; 404.
create or replace function public.marketing_review(p_ad uuid, p_decision text, p_note text default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_note   text := private.marketing_note(p_note);
  v_status text;
begin
  if p_decision is null or p_decision not in ('approve', 'reject') then
    raise exception 'the decision is approve or reject' using errcode = '22023', hint = 'bad_decision';
  end if;
  select a.status into v_status from public.marketing_ads a where a.id = p_ad for update;
  if not found then
    raise exception 'there is no such ad' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_status <> 'pending_review' then
    raise exception 'this ad isn''t waiting for review' using errcode = '42501', hint = 'ad_not_pending';
  end if;
  update public.marketing_ads a
     set status = case when p_decision = 'approve' then 'approved' else 'rejected' end,
         reviewed_by = v_me, reviewed_at = now(), review_note = v_note
   where a.id = p_ad;
  perform private.marketing_log(v_me, 'admin', case when p_decision = 'approve' then 'approved' else 'rejected' end,
                                p_ad, jsonb_strip_nulls(jsonb_build_object('note', v_note)));
  return private.marketing_ad_json(p_ad);
end;
$$;

-- Schedules an approved ad (or moves a scheduled one, or tries a failed one
-- again) on one platform at p_at: from 5 minutes ago (now) up to 400 days
-- ahead. Returns the ad. 400 bad_platform, bad_time; 403 ad_not_approved; 404.
create or replace function public.marketing_schedule(p_ad uuid, p_platform text, p_at timestamptz)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_status text;
begin
  if p_platform is null or p_platform not in ('tiktok', 'instagram', 'youtube', 'facebook') then
    raise exception 'unknown platform' using errcode = '22023', hint = 'bad_platform';
  end if;
  if p_at is null or p_at < now() - interval '5 minutes' or p_at > now() + interval '400 days' then
    raise exception 'pick a time from now on, within 400 days' using errcode = '22023', hint = 'bad_time';
  end if;
  select a.status into v_status from public.marketing_ads a where a.id = p_ad for update;
  if not found then
    raise exception 'there is no such ad' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_status not in ('approved', 'scheduled', 'failed') then
    raise exception 'only an approved ad can be scheduled' using errcode = '42501', hint = 'ad_not_approved';
  end if;
  update public.marketing_ads a
     set status = 'scheduled', platform = p_platform, scheduled_for = p_at, error = null
   where a.id = p_ad;
  perform private.marketing_log(v_me, 'admin', 'scheduled', p_ad,
                                jsonb_build_object('platform', p_platform, 'at', p_at));
  return private.marketing_ad_json(p_ad);
end;
$$;

-- Takes an approved, scheduled or failed ad out for good. Returns the ad.
-- 403 ad_not_withdrawable; 404.
create or replace function public.marketing_withdraw(p_ad uuid)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_status text;
begin
  select a.status into v_status from public.marketing_ads a where a.id = p_ad for update;
  if not found then
    raise exception 'there is no such ad' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_status not in ('approved', 'scheduled', 'failed') then
    raise exception 'only an approved or scheduled ad can be withdrawn' using errcode = '42501',
      hint = 'ad_not_withdrawable';
  end if;
  update public.marketing_ads a set status = 'withdrawn' where a.id = p_ad;
  perform private.marketing_log(v_me, 'admin', 'withdrawn', p_ad, jsonb_build_object('was', v_status));
  return private.marketing_ad_json(p_ad);
end;
$$;

-- Adds a campaign (p without id) or changes one (p.id; only the keys given
-- change). Keys: name (1..80), objective, audience, languages (cs, en; at
-- least one), platforms (tiktok, instagram, youtube, facebook), status
-- (draft, active, paused, ended), utm_campaign (^[a-z0-9-]{3,40}$, unique,
-- fixed once the campaign has left draft: sign-ups are counted under it),
-- starts_on, ends_on (dates, the end not before the start), notes (<= 2000).
-- Returns the id. 400 bad_campaign (not an object, another key) and
-- campaign_<field>; 403 utm_locked; 404; 409 utm_taken.
create or replace function public.marketing_save_campaign(p jsonb)
returns uuid
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  c_keys constant text[] := array['id', 'name', 'objective', 'audience', 'languages', 'platforms', 'status',
                                  'utm_campaign', 'starts_on', 'ends_on', 'notes'];
  v_me   uuid := private.admin_caller();
  v_old  public.marketing_campaigns;
  v_new  public.marketing_campaigns;
  v_id   uuid;
  v_txt  text;
begin
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_object_keys(p) k where not k = any (c_keys)) then
    raise exception 'a campaign is an object of its fields' using errcode = '22023', hint = 'bad_campaign';
  end if;
  if p ? 'id' and jsonb_typeof(p -> 'id') <> 'null' then
    begin
      v_id := (p ->> 'id')::uuid;
    exception when others then
      raise exception 'there is no such campaign' using errcode = 'PT404', hint = 'not_found';
    end;
    select * into v_old from public.marketing_campaigns c where c.id = v_id for update;
    if not found then
      raise exception 'there is no such campaign' using errcode = 'PT404', hint = 'not_found';
    end if;
    v_new := v_old;
  else
    v_new.id := gen_random_uuid();
    v_new.languages := array['cs', 'en'];
    v_new.platforms := array[]::text[];
    v_new.status := 'draft';
    v_new.created_at := now();
    v_new.created_by := v_me;
    if not (p ? 'name') then
      raise exception 'the campaign needs a name' using errcode = '22023', hint = 'campaign_name';
    elsif not (p ? 'objective') then
      raise exception 'the campaign needs an objective' using errcode = '22023', hint = 'campaign_objective';
    elsif not (p ? 'audience') then
      raise exception 'the campaign needs an audience' using errcode = '22023', hint = 'campaign_audience';
    elsif not (p ? 'utm_campaign') then
      raise exception 'the campaign needs its link name' using errcode = '22023', hint = 'campaign_utm';
    end if;
  end if;

  if p ? 'name' then
    v_txt := btrim(regexp_replace(coalesce(p ->> 'name', ''), '\s+', ' ', 'g'));
    if jsonb_typeof(p -> 'name') <> 'string' or char_length(v_txt) not between 1 and 80 then
      raise exception 'the name is 1 to 80 characters' using errcode = '22023', hint = 'campaign_name';
    end if;
    v_new.name := v_txt;
  end if;
  if p ? 'objective' then
    if jsonb_typeof(p -> 'objective') <> 'string'
       or (p ->> 'objective') not in ('awareness', 'worker_signups', 'employer_signups', 'feature') then
      raise exception 'unknown objective' using errcode = '22023', hint = 'campaign_objective';
    end if;
    v_new.objective := p ->> 'objective';
  end if;
  if p ? 'audience' then
    if jsonb_typeof(p -> 'audience') <> 'string'
       or (p ->> 'audience') not in ('workers', 'employers', 'parents', 'all') then
      raise exception 'unknown audience' using errcode = '22023', hint = 'campaign_audience';
    end if;
    v_new.audience := p ->> 'audience';
  end if;
  if p ? 'languages' then
    v_new.languages := private.marketing_pick(p -> 'languages', array['cs', 'en']);
    if v_new.languages is null or cardinality(v_new.languages) = 0 then
      raise exception 'pick Czech, English or both' using errcode = '22023', hint = 'campaign_languages';
    end if;
  end if;
  if p ? 'platforms' then
    v_new.platforms := private.marketing_pick(p -> 'platforms', array['tiktok', 'instagram', 'youtube', 'facebook']);
    if v_new.platforms is null then
      raise exception 'unknown platform' using errcode = '22023', hint = 'campaign_platforms';
    end if;
  end if;
  if p ? 'status' then
    if jsonb_typeof(p -> 'status') <> 'string' or (p ->> 'status') not in ('draft', 'active', 'paused', 'ended') then
      raise exception 'unknown status' using errcode = '22023', hint = 'campaign_status';
    end if;
    v_new.status := p ->> 'status';
  end if;
  if p ? 'utm_campaign' then
    if jsonb_typeof(p -> 'utm_campaign') <> 'string' or (p ->> 'utm_campaign') !~ '^[a-z0-9-]{3,40}$' then
      raise exception 'the link name is 3 to 40 small letters, digits or dashes' using errcode = '22023',
        hint = 'campaign_utm';
    end if;
    if v_old.id is not null and v_old.utm_campaign <> (p ->> 'utm_campaign') and v_old.status <> 'draft' then
      raise exception 'the link name of a campaign that has started stays' using errcode = '42501',
        hint = 'utm_locked';
    end if;
    v_new.utm_campaign := p ->> 'utm_campaign';
  end if;
  foreach v_txt in array array['starts_on', 'ends_on'] loop
    if p ? v_txt and jsonb_typeof(p -> v_txt) <> 'null'
       and (jsonb_typeof(p -> v_txt) <> 'string' or (p ->> v_txt) !~ '^\d{4}-\d{2}-\d{2}$'
            or private.marketing_date(p ->> v_txt) is null) then
      raise exception 'the dates are YYYY-MM-DD' using errcode = '22023', hint = 'campaign_dates';
    end if;
  end loop;
  if p ? 'starts_on' then
    v_new.starts_on := private.marketing_date(p ->> 'starts_on');
  end if;
  if p ? 'ends_on' then
    v_new.ends_on := private.marketing_date(p ->> 'ends_on');
  end if;
  if v_new.starts_on is not null and v_new.ends_on is not null and v_new.ends_on < v_new.starts_on then
    raise exception 'the campaign ends before it starts' using errcode = '22023', hint = 'campaign_dates';
  end if;
  if p ? 'notes' then
    if jsonb_typeof(p -> 'notes') not in ('string', 'null') or char_length(p ->> 'notes') > 2000 then
      raise exception 'the notes are at most 2000 characters' using errcode = '22023', hint = 'campaign_notes';
    end if;
    v_new.notes := nullif(btrim(p ->> 'notes'), '');
  end if;

  if exists (select 1 from public.marketing_campaigns c
              where c.utm_campaign = v_new.utm_campaign and c.id <> v_new.id) then
    raise exception 'another campaign has this link name' using errcode = '23505', hint = 'utm_taken';
  end if;

  if v_old.id is null then
    insert into public.marketing_campaigns select v_new.*;
    perform private.marketing_log(v_me, 'admin', 'campaign_created', null,
                                  jsonb_build_object('campaign', v_new.id, 'name', v_new.name,
                                                     'utm_campaign', v_new.utm_campaign));
  else
    update public.marketing_campaigns c
       set name = v_new.name, objective = v_new.objective, audience = v_new.audience, languages = v_new.languages,
           platforms = v_new.platforms, status = v_new.status, utm_campaign = v_new.utm_campaign,
           starts_on = v_new.starts_on, ends_on = v_new.ends_on, notes = v_new.notes
     where c.id = v_new.id;
    perform private.marketing_log(v_me, 'admin', 'campaign_updated', null,
                                  jsonb_build_object('campaign', v_new.id, 'name', v_new.name,
                                                     'utm_campaign', v_new.utm_campaign));
  end if;
  return v_new.id;
end;
$$;

-- Campaigns, newest first, each with `ads` (how many) and `signups` (all
-- counted so far).
create or replace function public.marketing_list_campaigns()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.admin_caller();
  return coalesce((
    select jsonb_agg(to_jsonb(c) || jsonb_build_object(
             'ads', (select count(*) from public.marketing_ads a where a.campaign_id = c.id),
             'signups', coalesce((select sum(s.count) from public.marketing_signups s
                                   where s.utm_campaign = c.utm_campaign), 0))
           order by c.created_at desc, c.id)
      from public.marketing_campaigns c), '[]'::jsonb);
end;
$$;

-- Changes the settings given in p (an object): automation_enabled,
-- ai_enabled (booleans; 400 bad_switch), concepts_per_day (0..10;
-- bad_concepts), variants_per_concept (1..4; bad_variants), formats
-- (bad_formats) and languages (bad_languages) (at least one each),
-- ai_monthly_budget_usd (0..50, cents; bad_ai_budget), paid_ads_budget_czk
-- (only 0: 403 paid_ads_off) and emergency_stop (true stops, as
-- marketing_emergency_stop; false only through it: 403 stop_separate).
-- Automation stays off while stopped (403 emergency_stopped). Any other key:
-- 400 bad_setting. Each change is logged once; returns the settings.
create or replace function public.marketing_update_settings(p jsonb)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  c_keys constant text[] := array['automation_enabled', 'emergency_stop', 'concepts_per_day',
                                  'variants_per_concept', 'formats', 'languages', 'ai_enabled',
                                  'ai_monthly_budget_usd', 'paid_ads_budget_czk'];
  v_me   uuid := private.admin_caller();
  v_old  public.marketing_settings;
  v_new  public.marketing_settings;
  v_n    numeric;
  v_diff jsonb;
  k      text;
begin
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_object_keys(p) x where not x = any (c_keys)) then
    raise exception 'unknown setting' using errcode = '22023', hint = 'bad_setting';
  end if;
  select * into v_old from public.marketing_settings s where s.id = 1 for update;
  v_new := v_old;

  foreach k in array array['automation_enabled', 'ai_enabled', 'emergency_stop'] loop
    if p ? k and jsonb_typeof(p -> k) <> 'boolean' then
      raise exception '% is on or off', k using errcode = '22023', hint = 'bad_switch';
    end if;
  end loop;
  if p ? 'concepts_per_day' then
    v_n := case when jsonb_typeof(p -> 'concepts_per_day') = 'number' then (p ->> 'concepts_per_day')::numeric end;
    if v_n is null or v_n <> trunc(v_n) or v_n not between 0 and 10 then
      raise exception 'concepts a day: 0 to 10' using errcode = '22023', hint = 'bad_concepts';
    end if;
    v_new.concepts_per_day := v_n::int;
  end if;
  if p ? 'variants_per_concept' then
    v_n := case when jsonb_typeof(p -> 'variants_per_concept') = 'number'
                then (p ->> 'variants_per_concept')::numeric end;
    if v_n is null or v_n <> trunc(v_n) or v_n not between 1 and 4 then
      raise exception 'variants per concept: 1 to 4' using errcode = '22023', hint = 'bad_variants';
    end if;
    v_new.variants_per_concept := v_n::int;
  end if;
  if p ? 'formats' then
    v_new.formats := private.marketing_pick(p -> 'formats',
                                            array['vertical', 'square', 'landscape', 'static-square', 'static-vertical']);
    if v_new.formats is null or cardinality(v_new.formats) = 0 then
      raise exception 'pick at least one format' using errcode = '22023', hint = 'bad_formats';
    end if;
  end if;
  if p ? 'languages' then
    v_new.languages := private.marketing_pick(p -> 'languages', array['cs', 'en']);
    if v_new.languages is null or cardinality(v_new.languages) = 0 then
      raise exception 'pick Czech, English or both' using errcode = '22023', hint = 'bad_languages';
    end if;
  end if;
  if p ? 'ai_monthly_budget_usd' then
    v_n := case when jsonb_typeof(p -> 'ai_monthly_budget_usd') = 'number'
                then (p ->> 'ai_monthly_budget_usd')::numeric end;
    if v_n is null or v_n not between 0 and 50 or v_n <> round(v_n, 2) then
      raise exception 'the monthly AI budget is 0 to 50 USD' using errcode = '22023', hint = 'bad_ai_budget';
    end if;
    v_new.ai_monthly_budget_usd := v_n;
  end if;
  if p ? 'paid_ads_budget_czk' then
    if (case when jsonb_typeof(p -> 'paid_ads_budget_czk') = 'number'
             then (p ->> 'paid_ads_budget_czk')::numeric <> 0 else true end) then
      raise exception 'paid advertising is off: it needs a separate decision' using errcode = '42501',
        hint = 'paid_ads_off';
    end if;
  end if;
  if p ? 'ai_enabled' then
    v_new.ai_enabled := (p ->> 'ai_enabled')::boolean;
  end if;
  if p ? 'emergency_stop' then
    if v_old.emergency_stop and not (p ->> 'emergency_stop')::boolean then
      raise exception 'the emergency stop is lifted with its own button' using errcode = '42501',
        hint = 'stop_separate';
    end if;
    if (p ->> 'emergency_stop')::boolean and not v_old.emergency_stop then
      perform public.marketing_emergency_stop(true);
      select * into v_old from public.marketing_settings s where s.id = 1;
      v_new.emergency_stop := true;
      v_new.automation_enabled := false;
    end if;
  end if;
  if p ? 'automation_enabled' then
    v_new.automation_enabled := (p ->> 'automation_enabled')::boolean;
    if v_new.automation_enabled and v_new.emergency_stop then
      raise exception 'the emergency stop is on: lift it first' using errcode = '42501', hint = 'emergency_stopped';
    end if;
  end if;

  select coalesce(jsonb_object_agg(n.key, n.value), '{}'::jsonb) into v_diff
    from jsonb_each(to_jsonb(v_new) - 'updated_at' - 'updated_by') n
   where n.value is distinct from (to_jsonb(v_old) -> n.key);
  if v_diff <> '{}'::jsonb then
    update public.marketing_settings s
       set automation_enabled = v_new.automation_enabled, concepts_per_day = v_new.concepts_per_day,
           variants_per_concept = v_new.variants_per_concept, formats = v_new.formats, languages = v_new.languages,
           ai_enabled = v_new.ai_enabled, ai_monthly_budget_usd = v_new.ai_monthly_budget_usd,
           updated_at = now(), updated_by = v_me
     where s.id = 1;
    perform private.marketing_log(v_me, 'admin', 'settings_updated', null, jsonb_build_object('changed', v_diff));
  end if;
  return private.marketing_settings_json();
end;
$$;

-- The emergency stop. On: emergency_stop, automation off, and every scheduled
-- ad back to approved (each logged `unscheduled`), so nothing goes out by
-- itself afterwards. Off: the stop is lifted; automation stays off until an
-- admin switches it on. Returns {settings, unscheduled (how many)}.
-- 400 bad_switch without p_on.
create or replace function public.marketing_emergency_stop(p_on boolean)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me  uuid := private.admin_caller();
  v_was boolean;
  v_n   int := 0;
  r     record;
begin
  if p_on is null then
    raise exception 'the stop is on or off' using errcode = '22023', hint = 'bad_switch';
  end if;
  select s.emergency_stop into v_was from public.marketing_settings s where s.id = 1 for update;
  if p_on then
    update public.marketing_settings s
       set emergency_stop = true, automation_enabled = false, updated_at = now(), updated_by = v_me
     where s.id = 1;
    for r in select a.id, a.platform, a.scheduled_for from public.marketing_ads a
              where a.status = 'scheduled' for update loop
      update public.marketing_ads a set status = 'approved' where a.id = r.id;
      perform private.marketing_log(v_me, 'admin', 'unscheduled', r.id,
                                    jsonb_build_object('platform', r.platform, 'at', r.scheduled_for,
                                                       'reason', 'emergency_stop'));
      v_n := v_n + 1;
    end loop;
    if not v_was or v_n > 0 then
      perform private.marketing_log(v_me, 'admin', 'emergency_stop_on', null, jsonb_build_object('unscheduled', v_n));
    end if;
  elsif v_was then
    update public.marketing_settings s
       set emergency_stop = false, updated_at = now(), updated_by = v_me
     where s.id = 1;
    perform private.marketing_log(v_me, 'admin', 'emergency_stop_off', null, null);
  end if;
  return jsonb_build_object('settings', private.marketing_settings_json(), 'unscheduled', v_n);
end;
$$;

-- The log, newest first, 1..500 (default 100), each with actor_name.
create or replace function public.marketing_events_list(p_limit int default 100)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int := least(greatest(coalesce(p_limit, 100), 1), 500);
begin
  perform private.admin_caller();
  return coalesce((
    select jsonb_agg(e.j order by e.id desc)
      from (select ev.id, to_jsonb(ev) || jsonb_build_object('actor_name', p.display_name) as j
              from public.marketing_events ev
              left join public.profiles p on p.id = ev.actor
             order by ev.id desc limit v_limit) e), '[]'::jsonb);
end;
$$;

-- The last p_days days (1..365, default 30): {days, since,
--   ads: each ad with numbers captured in that time, its latest numbers
--        (views, likes, comments, shares, clicks, captured_at),
--   signups: per campaign, Prague day, source and role,
--   variants: per template and variant, the sum of the ads' latest numbers}.
create or replace function public.marketing_analytics(p_days int default 30)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_days  int := least(greatest(coalesce(p_days, 30), 1), 365);
  v_since date := (now() at time zone 'Europe/Prague')::date - (v_days - 1);
  v_from  timestamptz := v_since::timestamp at time zone 'Europe/Prague';
begin
  perform private.admin_caller();
  return jsonb_build_object(
    'days', v_days,
    'since', v_since,
    'ads', coalesce((
      select jsonb_agg(jsonb_build_object(
               'ad_id', a.id, 'template', a.template, 'variant', a.variant, 'lang', a.lang, 'format', a.format,
               'status', a.status, 'platform', coalesce(m.platform, a.platform), 'campaign_id', a.campaign_id,
               'campaign_name', c.name, 'published_at', a.published_at, 'post_url', a.post_url,
               'captured_at', m.captured_at, 'views', m.views, 'likes', m.likes, 'comments', m.comments,
               'shares', m.shares, 'clicks', m.clicks)
             order by m.views desc nulls last, a.created_at desc)
        from public.marketing_ads a
        join lateral (select * from public.marketing_metrics mm where mm.ad_id = a.id
                       order by mm.captured_at desc, mm.id desc limit 1) m on true
        left join public.marketing_campaigns c on c.id = a.campaign_id
       where m.captured_at >= v_from), '[]'::jsonb),
    'signups', coalesce((
      select jsonb_agg(jsonb_build_object('day', s.day, 'utm_campaign', s.utm_campaign, 'campaign_id', c.id,
                                          'campaign_name', c.name, 'utm_source', s.utm_source, 'role', s.role,
                                          'count', s.count)
                       order by s.day desc, s.utm_campaign, s.utm_source, s.role)
        from public.marketing_signups s
        left join public.marketing_campaigns c on c.utm_campaign = s.utm_campaign
       where s.day >= v_since), '[]'::jsonb),
    'variants', coalesce((
      select jsonb_agg(jsonb_build_object('template', v.template, 'variant', v.variant, 'ads', v.ads,
                                          'views', v.views, 'likes', v.likes, 'comments', v.comments,
                                          'shares', v.shares, 'clicks', v.clicks)
                       order by v.template, v.variant)
        from (select a.template, a.variant, count(*) as ads, coalesce(sum(m.views), 0) as views,
                     coalesce(sum(m.likes), 0) as likes, coalesce(sum(m.comments), 0) as comments,
                     coalesce(sum(m.shares), 0) as shares, sum(m.clicks) as clicks
                from public.marketing_ads a
                join lateral (select * from public.marketing_metrics mm where mm.ad_id = a.id
                               order by mm.captured_at desc, mm.id desc limit 1) m on true
               where m.captured_at >= v_from
               group by a.template, a.variant) v), '[]'::jsonb));
end;
$$;

-- Names the account (handle) on a platform, or clears it with an empty one.
-- Whether it is connected is the worker's to say. Returns the account.
-- 400 bad_platform, bad_handle (over 100 characters or a line break).
create or replace function public.marketing_set_account(p_platform text, p_handle text)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_handle text := nullif(btrim(coalesce(p_handle, '')), '');
  v_out    jsonb;
begin
  if p_platform is null or p_platform not in ('tiktok', 'instagram', 'youtube', 'facebook') then
    raise exception 'unknown platform' using errcode = '22023', hint = 'bad_platform';
  end if;
  if char_length(v_handle) > 100 or v_handle ~ '[[:cntrl:]]' then
    raise exception 'the handle is one line of at most 100 characters' using errcode = '22023', hint = 'bad_handle';
  end if;
  update public.marketing_accounts x set handle = v_handle where x.platform = p_platform
  returning to_jsonb(x) into v_out;
  perform private.marketing_log(v_me, 'admin', 'account_handle', null,
                                jsonb_build_object('platform', p_platform, 'handle', v_handle));
  return v_out;
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. The private bucket
-- -----------------------------------------------------------------------------

-- As the id-documents bucket is made (20261214000100_verification.sql): an
-- insert only, which the hosted project's postgres role may do.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('marketing', 'marketing', false, 62914560, '{video/mp4,image/jpeg,image/png,text/plain}')
on conflict (id) do nothing;

-- Admins download (and so preview) the files; only the service key writes,
-- replaces or deletes them (no other policy on the bucket). The policy runs as
-- the signed-in user, so it asks public.am_i_admin(), which is
-- private.is_admin(auth.uid()) (private.is_admin itself stays closed to
-- clients).
drop policy if exists marketing_select_admin on storage.objects;
create policy marketing_select_admin on storage.objects
  for select to authenticated
  using (bucket_id = 'marketing' and (select public.am_i_admin()));

-- -----------------------------------------------------------------------------
-- 7. Grants, written out (default privileges only cover the role that set them)
-- -----------------------------------------------------------------------------

revoke all on function private.marketing_ads_guard(), private.marketing_attribution(),
  private.marketing_attribution_identity(), private.marketing_log(uuid, text, text, uuid, jsonb), private.marketing_settings_json(),
  private.marketing_note(text), private.marketing_pick(jsonb, text[]), private.marketing_date(text),
  private.marketing_ad_json(uuid)
  from public, anon, authenticated;

revoke all on function public.marketing_overview(), public.marketing_list_ads(text, int),
  public.marketing_review(uuid, text, text), public.marketing_schedule(uuid, text, timestamptz),
  public.marketing_withdraw(uuid), public.marketing_save_campaign(jsonb), public.marketing_list_campaigns(),
  public.marketing_update_settings(jsonb), public.marketing_emergency_stop(boolean),
  public.marketing_events_list(int), public.marketing_analytics(int), public.marketing_set_account(text, text)
  from public, anon, authenticated;
grant execute on function public.marketing_overview(), public.marketing_list_ads(text, int),
  public.marketing_review(uuid, text, text), public.marketing_schedule(uuid, text, timestamptz),
  public.marketing_withdraw(uuid), public.marketing_save_campaign(jsonb), public.marketing_list_campaigns(),
  public.marketing_update_settings(jsonb), public.marketing_emergency_stop(boolean),
  public.marketing_events_list(int), public.marketing_analytics(int), public.marketing_set_account(text, text)
  to authenticated;

notify pgrst, 'reload schema';
