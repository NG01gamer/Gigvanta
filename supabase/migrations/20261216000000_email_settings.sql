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

notify pgrst, 'reload schema';
