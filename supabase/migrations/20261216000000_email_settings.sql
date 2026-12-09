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

notify pgrst, 'reload schema';
