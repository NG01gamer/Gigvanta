-- Email settings per account.
--
-- Gigvanta can tell people by email that something is waiting for them. The
-- emails come in three groups: applications, messages and the account. All
-- three are on for everyone until the person turns one off, so an account
-- without a row in public.email_settings gets all three.
--
-- Additive only: new tables and functions. No existing table changes, so
-- apps that read with select=* keep working. Every statement can run twice.

-- -----------------------------------------------------------------------------
-- 1. The settings: one row per account, written only by its owner
-- -----------------------------------------------------------------------------

create table if not exists public.email_settings (
  user_id      uuid primary key default auth.uid() references public.profiles (id) on delete cascade,
  applications text not null default 'on'
               constraint email_settings_applications_check check (applications in ('on', 'off')),
  messages     text not null default 'on'
               constraint email_settings_messages_check check (messages in ('on', 'off')),
  account      text not null default 'on'
               constraint email_settings_account_check check (account in ('on', 'off')),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

-- The server sets both times: created_at once, updated_at on every write.
create or replace function private.email_settings_touch()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.created_at := now();
  else
    new.created_at := old.created_at;
  end if;
  new.updated_at := now();
  return new;
end;
$$;

revoke all on function private.email_settings_touch() from public, anon, authenticated;

drop trigger if exists email_settings_touch on public.email_settings;
create trigger email_settings_touch before insert or update on public.email_settings
  for each row execute function private.email_settings_touch();

alter table public.email_settings enable row level security;

drop policy if exists email_settings_select_own on public.email_settings;
create policy email_settings_select_own on public.email_settings
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists email_settings_insert_own on public.email_settings;
create policy email_settings_insert_own on public.email_settings
  for insert to authenticated with check (user_id = (select auth.uid()));

drop policy if exists email_settings_update_own on public.email_settings;
create policy email_settings_update_own on public.email_settings
  for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

revoke all on table public.email_settings from public, anon, authenticated;
grant select on table public.email_settings to authenticated;
grant insert (user_id, applications, messages, account) on table public.email_settings to authenticated;
grant update (applications, messages, account) on table public.email_settings to authenticated;

-- -----------------------------------------------------------------------------
-- 2. Sending config and stop links
-- -----------------------------------------------------------------------------

-- One row. Sending stays off until the owner switches it on. The limits are
-- Resend's free plan; a null limit means no limit. The stop key signs every
-- stop link: it is made once, and running this file again keeps it, so links
-- already sent keep working.
create table if not exists private.email_config (
  id                 boolean primary key default true constraint email_config_id_check check (id),
  sending            boolean not null default false,
  sending_since      timestamptz,
  from_address       text not null default 'Gigvanta <upozorneni@gigvanta.eu>',
  api_url            text not null default 'https://api.resend.com',
  daily_limit        int default 100,
  monthly_limit      int default 3000,
  daily_reserve      int not null default 25,
  monthly_reserve    int not null default 400,
  request_timeout_ms int not null default 20000,
  paused_reason      text,
  paused_until       timestamptz,
  stop_key           bytea not null
);

insert into private.email_config (id, stop_key) values (true, extensions.gen_random_bytes(32))
on conflict do nothing;

revoke all on table private.email_config from public, anon, authenticated;

-- A stop link's token: version byte 1, the account id, and the first 16
-- bytes of an HMAC-SHA256 of the account id under the stop key, as
-- base64url without padding (always 44 characters).
create or replace function private.email_stop_token(p_user uuid)
returns text
language sql stable
set search_path = ''
as $$
  select translate(encode('\x01'::bytea || uuid_send(p_user)
                          || substring(extensions.hmac(convert_to('gigvanta-email-off:' || p_user::text, 'UTF8'),
                                                       c.stop_key, 'sha256') from 1 for 16),
                          'base64'),
                   '+/', '-_')
    from private.email_config c
   where c.id;
$$;

revoke all on function private.email_stop_token(uuid) from public, anon, authenticated;

-- The account a stop link's token was made for, or null for anything that is
-- not such a token (null included). Never raises.
create or replace function private.email_token_user(p_token text)
returns uuid
language plpgsql stable
set search_path = ''
as $$
declare
  v_raw  bytea;
  v_user uuid;
begin
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{44}$' then
    return null;
  end if;
  begin
    v_raw := decode(translate(p_token, '-_', '+/'), 'base64');
  exception when others then
    return null;
  end;
  if length(v_raw) <> 33 or get_byte(v_raw, 0) <> 1 then
    return null;
  end if;
  v_user := encode(substring(v_raw from 2 for 16), 'hex')::uuid;
  if private.email_stop_token(v_user) is distinct from p_token then
    return null;
  end if;
  return v_user;
end;
$$;

revoke all on function private.email_token_user(text) from public, anon, authenticated;

-- The stop link: turns one group (or all three) off for the account the
-- token was made for, without signing in. A token that is not good is
-- refused with HTTP 403 (hint bad_link), an unknown group with HTTP 400
-- (hint bad_group). An account that is gone gets the same answer as any
-- other, and nothing is written.
create or replace function public.email_unsubscribe(p_token text, p_group text)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_user uuid;
begin
  if p_group is null or p_group not in ('applications', 'messages', 'account', 'all') then
    raise exception 'unknown email group' using errcode = '22023', hint = 'bad_group';
  end if;
  v_user := private.email_token_user(p_token);
  if v_user is null then
    raise exception 'this link is not valid' using errcode = 'PT403', hint = 'bad_link';
  end if;
  insert into public.email_settings as s (user_id, applications, messages, account)
  select p.id,
         case when p_group in ('applications', 'all') then 'off' else 'on' end,
         case when p_group in ('messages', 'all') then 'off' else 'on' end,
         case when p_group in ('account', 'all') then 'off' else 'on' end
    from public.profiles p
   where p.id = v_user
  on conflict (user_id) do update
     set applications = case when p_group in ('applications', 'all') then 'off' else s.applications end,
         messages     = case when p_group in ('messages', 'all') then 'off' else s.messages end,
         account      = case when p_group in ('account', 'all') then 'off' else s.account end;
  return jsonb_build_object('group', p_group);
end;
$$;

revoke all on function public.email_unsubscribe(text, text) from public, anon, authenticated;
grant execute on function public.email_unsubscribe(text, text) to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 3. The record of each email: no address, no subject, no content
-- -----------------------------------------------------------------------------

-- One post to Resend with up to 100 emails. The payload is kept only until
-- Resend has answered.
create table if not exists private.email_batches (
  id             uuid primary key default gen_random_uuid(),
  net_request_id bigint,
  payload        jsonb,
  user_ids       uuid[] not null default '{}',
  is_test        boolean not null default false,
  attempts       int not null default 0,
  state          text not null default 'waiting'
                 constraint email_batches_state_check check (state in ('waiting', 'retry', 'answered', 'failed')),
  posted_at      timestamptz,
  next_try_at    timestamptz,
  created_at     timestamptz not null default now()
);

-- One email to one account (user_id null: an owner's test email): its group,
-- how many notifications it covered, and what became of it. An email Resend
-- did not take is deleted, so its notifications are planned again.
create table if not exists private.emails (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid references public.profiles (id) on delete cascade,
  grp         text not null constraint emails_grp_check check (grp in ('applications', 'messages', 'account')),
  item_count  int not null,
  state       text not null constraint emails_state_check check (state in ('sending', 'sent', 'failed')),
  batch_id    uuid references private.email_batches (id) on delete set null,
  batch_index smallint,
  resend_id   text,
  error       text constraint emails_error_check check (char_length(error) <= 40),
  created_at  timestamptz not null,
  sent_at     timestamptz,
  updated_at  timestamptz not null default now()
);

create index if not exists emails_user_grp_created_idx on private.emails (user_id, grp, created_at desc);
create index if not exists emails_batch_idx on private.emails (batch_id);

-- Which notifications an email covered (each one is emailed at most once).
create table if not exists private.email_items (
  notification_id uuid primary key references public.notifications (id) on delete cascade,
  email_id        uuid not null references private.emails (id) on delete cascade
);

create index if not exists email_items_email_idx on private.email_items (email_id);

-- Finding the unread notifications that may be due an email.
create index if not exists notifications_unread_created_idx on public.notifications (created_at) where not read;

revoke all on table private.email_batches, private.emails, private.email_items from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 4. The data export: the own email settings and the record of each email
-- -----------------------------------------------------------------------------

-- As in 20261214000200_verification_decisions.sql, with email_settings and
-- emails; search_path as 20261214000400 set it.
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
                          from private.emails e where e.user_id = v_uid), '[]'));
end;
$$;

revoke all on function public.export_my_data() from public, anon, authenticated;
grant execute on function public.export_my_data() to authenticated;

notify pgrst, 'reload schema';
