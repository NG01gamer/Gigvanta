-- Saved searches.
--
-- A person keeps up to 10 Find work searches, each a name and the filters
-- as the website writes them into its address (key -> text). The website
-- counts the jobs created since last_seen_at that match ("N new") and moves
-- last_seen_at when the search is opened. alert and last_alert_at are for
-- the daily alert emails; only the server writes last_alert_at.
--
-- Only the owner reads and writes their searches. They are in the data
-- download and are deleted with the account.
--
-- Refusals: 400 (23514) hint bad_filters for filters that aren't an object
-- of at most 15 keys a..z (1-20 letters) with text values of at most 200
-- characters (every writer); 403 (42501) hint too_many_searches for an 11th
-- search, counted under a per-person lock so two saves at once can't both
-- pass; 403 hint id_fixed for a change of id or user_id.
--
-- Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. The table
-- -----------------------------------------------------------------------------

create table if not exists public.saved_searches (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  -- At most 60 characters, not only spaces or line breaks (as JavaScript's trim() sees them).
  name          text not null check (char_length(name) <= 60
                                     and name ~ '[^[:space:]\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]'),
  filters       jsonb not null default '{}',
  alert         text not null default 'off' check (alert in ('off', 'daily')),
  last_seen_at  timestamptz not null default now(),
  last_alert_at timestamptz,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default clock_timestamp()
);

create index if not exists saved_searches_user_idx on public.saved_searches (user_id);

alter table public.saved_searches enable row level security;

drop policy if exists saved_searches_select_own on public.saved_searches;
create policy saved_searches_select_own on public.saved_searches
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists saved_searches_insert_own on public.saved_searches;
create policy saved_searches_insert_own on public.saved_searches
  for insert to authenticated with check (user_id = (select auth.uid()));

drop policy if exists saved_searches_update_own on public.saved_searches;
create policy saved_searches_update_own on public.saved_searches
  for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists saved_searches_delete_own on public.saved_searches;
create policy saved_searches_delete_own on public.saved_searches
  for delete to authenticated using (user_id = (select auth.uid()));

revoke all on public.saved_searches from public, anon, authenticated;
grant select, insert, update, delete on public.saved_searches to authenticated;
grant all on public.saved_searches to service_role;

-- -----------------------------------------------------------------------------
-- 2. The guard
-- -----------------------------------------------------------------------------

create or replace function private.saved_searches_guard()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  -- Every writer: the filters as the website keeps them in its address.
  if jsonb_typeof(new.filters) is distinct from 'object'
     or (select count(*) from jsonb_object_keys(new.filters)) > 15
     or exists (select 1 from jsonb_each(new.filters) f
                 where f.key !~ '^[a-z]{1,20}$'
                    or jsonb_typeof(f.value) <> 'string'
                    or char_length(f.value #>> '{}') > 200) then
    raise exception using errcode = '23514', hint = 'bad_filters',
      message = 'saved_searches.filters: at most 15 keys a-z (1-20 letters), each with text of at most 200 characters';
  end if;

  if not private.from_client() then
    return new;
  end if;

  if tg_op = 'INSERT' then
    -- Held until the request's transaction ends, so a second save at the
    -- same moment counts this one.
    perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text || ':saved_searches', 0));
    if (select count(*) from public.saved_searches s where s.user_id = auth.uid()) >= 10 then
      raise exception using errcode = '42501', hint = 'too_many_searches',
        message = 'You can keep up to 10 saved searches. Delete one first.';
    end if;
    new.created_at := now();
    new.last_seen_at := now();
    new.last_alert_at := null;
  else
    if new.id is distinct from old.id then
      raise exception 'id cannot change' using errcode = '42501', hint = 'id_fixed';
    end if;
    if new.user_id is distinct from old.user_id then
      raise exception 'user_id cannot change' using errcode = '42501', hint = 'id_fixed';
    end if;
    if new.last_seen_at is distinct from old.last_seen_at then
      new.last_seen_at := now();
    end if;
    new.last_alert_at := old.last_alert_at;
  end if;
  return new;
end;
$$;

revoke all on function private.saved_searches_guard() from public, anon, authenticated;

drop trigger if exists saved_searches_guard on public.saved_searches;
create trigger saved_searches_guard
  before insert or update on public.saved_searches
  for each row execute function private.saved_searches_guard();

drop trigger if exists zz_touch_updated_at on public.saved_searches;
create trigger zz_touch_updated_at
  before insert or update on public.saved_searches
  for each row execute function private.touch_updated_at();

-- -----------------------------------------------------------------------------
-- 3. The data download
-- -----------------------------------------------------------------------------

-- As in 20261216000000_email_settings.sql, with saved_searches.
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
    'reviews_received', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                    from public.reviews r where r.target_id = v_uid), '[]'),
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

alter function public.export_my_data() set search_path = '';

notify pgrst, 'reload schema';
